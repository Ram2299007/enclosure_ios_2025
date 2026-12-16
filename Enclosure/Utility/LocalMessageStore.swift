import Foundation
import SQLite3

/// 1:1 chat history on the phone (roadmap #16). Same table as Android LocalMessageStore:
/// one row per message, the message dictionary (Firebase/Android field names) as JSON.
/// Messages arrive from the realtime server's inbox and are deleted there once stored here.
final class LocalMessageStore {
    static let shared = LocalMessageStore()

    static let statusPending = 0    // ours, not yet stored by the server
    static let statusSent = 1       // ours, stored by the server
    static let statusDelivered = 2  // ours, the recipient's phone has it
    static let statusReceived = 10  // theirs

    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "LocalMessageStore")
    private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent("local_messages.sqlite").path
        if sqlite3_open(path, &db) != SQLITE_OK {
            NSLog("❌ [LocalMessageStore] cannot open database")
            db = nil
            return
        }
        exec("""
            CREATE TABLE IF NOT EXISTS messages (
              chat_uid TEXT NOT NULL, model_id TEXT NOT NULL, from_uid TEXT NOT NULL,
              ts INTEGER NOT NULL, status INTEGER NOT NULL, body TEXT NOT NULL,
              PRIMARY KEY (chat_uid, model_id));
            CREATE INDEX IF NOT EXISTS messages_chat_ts ON messages(chat_uid, ts);
            CREATE INDEX IF NOT EXISTS messages_status ON messages(status);
            CREATE TABLE IF NOT EXISTS events (id TEXT PRIMARY KEY, frame TEXT NOT NULL, created INTEGER NOT NULL);
            """)
    }

    // MARK: - Writes

    /// Insert or replace; keeps a higher status (e.g. delivered) for our own messages.
    func put(chatUid: String, modelId: String, fromUid: String, ts: Int64, status: Int, body: [String: Any]) {
        guard let json = Self.json(body) else { return }
        queue.sync {
            var existing = -1
            query("SELECT status FROM messages WHERE chat_uid=? AND model_id=?", [chatUid, modelId]) { stmt in
                existing = Int(sqlite3_column_int(stmt, 0))
            }
            let newStatus = (existing > status && existing != Self.statusReceived) ? existing : status
            run("INSERT OR REPLACE INTO messages (chat_uid, model_id, from_uid, ts, status, body) VALUES (?,?,?,?,?,?)",
                [chatUid, modelId, fromUid, ts, newStatus, json])
        }
    }

    func setStatus(modelId: String, status: Int) {
        queue.sync {
            run("UPDATE messages SET status=? WHERE model_id=? AND status<? AND status<>?",
                [status, modelId, status, Self.statusReceived])
        }
    }

    /// A text message was edited (kind "edit"): new text, marked "edited". Returns whether it was found.
    @discardableResult
    func editText(chatUid: String, modelId: String, text: String) -> Bool {
        return queue.sync {
            var body: [String: Any]?
            query("SELECT body FROM messages WHERE chat_uid=? AND model_id=?", [chatUid, modelId]) { stmt in
                if let c = sqlite3_column_text(stmt, 0) { body = Self.dict(String(cString: c)) }
            }
            guard var b = body else { return false }
            b["message"] = text
            b["edited"] = "1"
            guard let json = Self.json(b) else { return false }
            run("UPDATE messages SET body=? WHERE chat_uid=? AND model_id=?", [json, chatUid, modelId])
            return true
        }
    }

    /// A live location moved or ended (kind "edit" with live=true): new text, not marked "edited".
    @discardableResult
    func setLiveText(chatUid: String, modelId: String, text: String) -> Bool {
        return queue.sync {
            var body: [String: Any]?
            query("SELECT body FROM messages WHERE chat_uid=? AND model_id=?", [chatUid, modelId]) { stmt in
                if let c = sqlite3_column_text(stmt, 0) { body = Self.dict(String(cString: c)) }
            }
            guard var b = body else { return false }
            b["message"] = text
            guard let json = Self.json(b) else { return false }
            run("UPDATE messages SET body=? WHERE chat_uid=? AND model_id=?", [json, chatUid, modelId])
            return true
        }
    }

    /// Replace one message's reactions. Returns false if we don't have that message.
    @discardableResult
    func setReactions(chatUid: String, modelId: String, emojiModel: [[String: String]], emojiCount: String) -> Bool {
        return queue.sync {
            var body: [String: Any]?
            query("SELECT body FROM messages WHERE chat_uid=? AND model_id=?", [chatUid, modelId]) { stmt in
                if let c = sqlite3_column_text(stmt, 0) { body = Self.dict(String(cString: c)) }
            }
            guard var b = body else { return false }
            b["emojiModel"] = emojiModel
            b["emojiCount"] = emojiCount
            guard let json = Self.json(b) else { return false }
            run("UPDATE messages SET body=? WHERE chat_uid=? AND model_id=?", [json, chatUid, modelId])
            return true
        }
    }

    /// Removes a whole chat's history from the phone.
    /// Server-wide fresh start (ChatReset): every chat, group history and queued event.
    func clearAll() {
        queue.sync {
            run("DELETE FROM messages", [])
            run("DELETE FROM events", [])
        }
    }

    func clearChat(chatUid: String) {
        queue.sync { run("DELETE FROM messages WHERE chat_uid=?", [chatUid]) }
    }

    func delete(chatUid: String, modelId: String) {
        queue.sync { run("DELETE FROM messages WHERE chat_uid=? AND model_id=?", [chatUid, modelId]) }
    }

    // MARK: - Events (reactions/deletes waiting for the server's "sent"; kept across restarts)

    func addEvent(id: String, frame: String) {
        queue.sync {
            run("INSERT OR REPLACE INTO events (id, frame, created) VALUES (?,?,?)",
                [id, frame, Int64(Date().timeIntervalSince1970 * 1000)])
        }
    }

    func removeEvent(id: String) {
        queue.sync { run("DELETE FROM events WHERE id=?", [id]) }
    }

    /// Frames not yet confirmed by the server, oldest first (drops ones older than 30 days).
    func pendingEvents() -> [String] {
        return queue.sync {
            run("DELETE FROM events WHERE created<?", [Int64(Date().timeIntervalSince1970 * 1000) - 30 * 86_400_000])
            var out: [String] = []
            query("SELECT frame FROM events ORDER BY created LIMIT 500", []) { stmt in
                if let f = sqlite3_column_text(stmt, 0) { out.append(String(cString: f)) }
            }
            return out
        }
    }

    // MARK: - Reads

    /// The chat a message belongs to, or nil.
    func chatOf(modelId: String) -> String? {
        return queue.sync {
            var chat: String?
            query("SELECT chat_uid FROM messages WHERE model_id=? LIMIT 1", [modelId]) { stmt in
                if let c = sqlite3_column_text(stmt, 0) { chat = String(cString: c) }
            }
            return chat
        }
    }

    /// One message, or nil if this phone doesn't have it.
    func getMessage(chatUid: String, modelId: String) -> [String: Any]? {
        return queue.sync {
            var body: [String: Any]?
            query("SELECT body FROM messages WHERE chat_uid=? AND model_id=?", [chatUid, modelId]) { stmt in
                if let c = sqlite3_column_text(stmt, 0) { body = Self.dict(String(cString: c)) }
            }
            return body
        }
    }

    /// #18b-2: a message we sent in this chat (to send it again), or nil.
    func ownMessage(chatUid: String, modelId: String, myUid: String) -> [String: Any]? {
        return queue.sync {
            var body: [String: Any]?
            query("SELECT body FROM messages WHERE chat_uid=? AND model_id=? AND from_uid=?", [chatUid, modelId, myUid]) { stmt in
                if let c = sqlite3_column_text(stmt, 0) { body = Self.dict(String(cString: c)) }
            }
            return body
        }
    }

    /// Our messages the server hasn't confirmed yet: (modelId, chatUid, body).
    func pending(myUid: String) -> [(String, String, [String: Any])] {
        return queue.sync {
            var out: [(String, String, [String: Any])] = []
            query("SELECT model_id, chat_uid, body FROM messages WHERE status=? AND from_uid=? ORDER BY ts LIMIT 500",
                  [Self.statusPending, myUid]) { stmt in
                guard let m = sqlite3_column_text(stmt, 0), let c = sqlite3_column_text(stmt, 1),
                      let b = sqlite3_column_text(stmt, 2), let d = Self.dict(String(cString: b)) else { return }
                out.append((String(cString: m), String(cString: c), d))
            }
            return out
        }
    }

    /// Newest first, older than beforeTs, with each row's ts (used for group histories).
    func pageWithTs(chatUid: String, beforeTs: Int64 = Int64.max, limit: Int = 30) -> [([String: Any], Int64)] {
        return queue.sync {
            var out: [([String: Any], Int64)] = []
            query("SELECT body, ts FROM messages WHERE chat_uid=? AND ts<? ORDER BY ts DESC LIMIT ?",
                  [chatUid, beforeTs, limit]) { stmt in
                if let b = sqlite3_column_text(stmt, 0), let d = Self.dict(String(cString: b)) {
                    out.append((d, sqlite3_column_int64(stmt, 1)))
                }
            }
            return out
        }
    }

    /// Newest first, older than beforeTs.
    func page(chatUid: String, beforeTs: Int64 = Int64.max, limit: Int = 30) -> [[String: Any]] {
        return queue.sync {
            var out: [[String: Any]] = []
            query("SELECT body, status FROM messages WHERE chat_uid=? AND ts<? ORDER BY ts DESC LIMIT ?",
                  [chatUid, beforeTs, limit]) { stmt in
                if let b = sqlite3_column_text(stmt, 0), var d = Self.dict(String(cString: b)) {
                    // Once the server has it, our message is no longer "sending" (stops the progress)
                    if sqlite3_column_int(stmt, 1) != Int32(Self.statusPending) { d["receiverLoader"] = 1 }
                    out.append(d)
                }
            }
            return out
        }
    }

    // MARK: - #12 backup

    /// True when no message is stored yet (fresh install / new login).
    func isEmpty() -> Bool {
        return queue.sync {
            var any = false
            query("SELECT 1 FROM messages LIMIT 1", []) { _ in any = true }
            return !any
        }
    }

    /// Web phase 2 (HistorySync): rows with ts > afterTs, oldest first, at most the newest
    /// `limit`. Same keys as backupRows (body is the JSON string).
    func allSince(afterTs: Int64, limit: Int) -> [[String: Any]] {
        return queue.sync {
            var out: [[String: Any]] = []
            query("""
                SELECT chat_uid, model_id, from_uid, ts, status, body FROM
                  (SELECT * FROM messages WHERE ts>? ORDER BY ts DESC LIMIT ?) ORDER BY ts
                """, [afterTs, limit]) { st in
                func text(_ i: Int32) -> String { sqlite3_column_text(st, i).map { String(cString: $0) } ?? "" }
                out.append(["chat_uid": text(0), "model_id": text(1), "from_uid": text(2),
                            "ts": sqlite3_column_int64(st, 3), "status": Int(sqlite3_column_int(st, 4)), "body": text(5)])
            }
            return out
        }
    }

    /// Every message row as stored (body is the JSON string), oldest first.
    func backupRows() -> [[String: Any]] {
        return queue.sync {
            var out: [[String: Any]] = []
            query("SELECT chat_uid, model_id, from_uid, ts, status, body FROM messages ORDER BY ts", []) { st in
                func text(_ i: Int32) -> String { sqlite3_column_text(st, i).map { String(cString: $0) } ?? "" }
                out.append(["chat_uid": text(0), "model_id": text(1), "from_uid": text(2),
                            "ts": sqlite3_column_int64(st, 3), "status": Int(sqlite3_column_int(st, 4)), "body": text(5)])
            }
            return out
        }
    }

    /// Adds rows that are not here yet (same chat + message id are kept). Returns how many were new.
    func restoreRows(_ rows: [[String: Any]]) -> Int {
        return queue.sync {
            guard let db = db else { return 0 }
            var added = 0
            exec("BEGIN")
            for r in rows {
                guard let chat = r["chat_uid"] as? String, let id = r["model_id"] as? String,
                      let from = r["from_uid"] as? String, let body = r["body"] as? String else { continue }
                let ts = (r["ts"] as? NSNumber)?.int64Value ?? 0
                let status = (r["status"] as? NSNumber)?.intValue ?? Self.statusReceived
                run("INSERT OR IGNORE INTO messages (chat_uid, model_id, from_uid, ts, status, body) VALUES (?,?,?,?,?,?)",
                    [chat, id, from, ts, status, body])
                added += Int(sqlite3_changes(db))
            }
            exec("COMMIT")
            return added
        }
    }

    // MARK: - SQLite helpers (call on `queue`)

    private func exec(_ sql: String) {
        guard let db = db else { return }
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    private func bind(_ stmt: OpaquePointer?, _ args: [Any]) {
        for (i, a) in args.enumerated() {
            let idx = Int32(i + 1)
            switch a {
            case let v as Int: sqlite3_bind_int64(stmt, idx, Int64(v))
            case let v as Int64: sqlite3_bind_int64(stmt, idx, v)
            case let v as String: sqlite3_bind_text(stmt, idx, v, -1, SQLITE_TRANSIENT)
            default: sqlite3_bind_null(stmt, idx)
            }
        }
    }

    private func run(_ sql: String, _ args: [Any]) {
        guard let db = db else { return }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        bind(stmt, args)
        sqlite3_step(stmt)
        sqlite3_finalize(stmt)
    }

    private func query(_ sql: String, _ args: [Any], _ row: (OpaquePointer?) -> Void) {
        guard let db = db else { return }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        bind(stmt, args)
        while sqlite3_step(stmt) == SQLITE_ROW { row(stmt) }
        sqlite3_finalize(stmt)
    }

    static func json(_ obj: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(obj),
              let data = try? JSONSerialization.data(withJSONObject: obj) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func dict(_ json: String) -> [String: Any]? {
        guard let data = json.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
