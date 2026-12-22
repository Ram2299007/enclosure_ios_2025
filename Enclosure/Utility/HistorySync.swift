import Foundation

/// Web phase 2: copies the last 3 months of chats to a browser that was just linked
/// (Enclosure Web). Same as Android HistorySync.
///
/// The history is cut into parts of about 40 KB. Each part is end-to-end encrypted for the
/// browser's own key only (additional data "enclosure-e2e-v1|me|me|id") and sent through the
/// inbox as kind "sync" to that one browser; the server cannot read it. Plaintext of a part:
/// {"v":1,"part":n,"total":N,"items":[{"chat","id","from","ts","status","body"}]} with
/// body = the stored message. An empty history still sends one part, so the browser knows the
/// copy is complete.
enum HistorySync {
    static let windowMs: Int64 = 90 * 24 * 3600 * 1000
    private static let partBytes = 40 * 1024
    private static let maxMessages = 50000

    /// Starts the copy for `device` ("w12") in the background.
    static func start(device: String) {
        DispatchQueue.global(qos: .utility).async {
            do { try run(device: device) } catch {
                NSLog("❌ [HistorySync] Copy to \(device) failed: \(error)")
            }
        }
    }

    private static func run(device: String) throws {
        let myUid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        guard !myUid.isEmpty, let mine = E2EKeys.myPrivateKey() else { return }
        E2EKeys.forget(myUid)   // the browser was linked a moment ago: fetch my devices again
        guard let devPub = try E2EKeys.devices(of: myUid)[device] else {
            NSLog("⚠️ [HistorySync] No key for \(device) yet")
            return
        }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let rows = LocalMessageStore.shared.allSince(afterTs: now - windowMs, limit: maxMessages)
        var parts: [[[String: Any]]] = []
        var cur: [[String: Any]] = []
        var size = 0
        for r in rows {
            if let chat = r["chat_uid"] as? String, chat.hasPrefix("grp:") { continue }   // our group history: the browser shows groups from the 1:1 copies
            guard let bodyJson = r["body"] as? String, let body = LocalMessageStore.dict(bodyJson) else { continue }
            let item: [String: Any] = ["chat": r["chat_uid"] ?? "", "id": r["model_id"] ?? "",
                                       "from": r["from_uid"] ?? "", "ts": r["ts"] ?? 0,
                                       "status": r["status"] ?? 0, "body": body]
            guard let data = try? JSONSerialization.data(withJSONObject: item) else { continue }
            let len = data.count
            if len > partBytes { continue }   // cannot fit one part (should not happen)
            if size + len > partBytes && !cur.isEmpty {
                parts.append(cur); cur = []; size = 0
            }
            cur.append(item)
            size += len
        }
        parts.append(cur)   // the last (or only, maybe empty) part

        let stamp = String(now, radix: 36)
        for (n, items) in parts.enumerated() {
            let id = "sy:\(device):\(stamp):\(n)"
            let plain: [String: Any] = ["v": 1, "part": n, "total": parts.count, "items": items]
            let plainData = try JSONSerialization.data(withJSONObject: plain)
            let env = try E2ECrypto.seal(plainData, aad: E2ECrypto.aad(from: myUid, to: myUid, id: id),
                                         sender: mine, receiverPublic: devPub)
            let frame: [String: Any] = ["t": "send", "id": id, "to": myUid, "kind": "sync",
                                        "body": ["e2e": ["v": 1, "in": "devs"]],
                                        "devs": [device: env]]
            guard let json = LocalMessageStore.json(frame) else { continue }
            InboxClient.shared.sendPrepared(id: id, frame: json)
            if n + 1 < parts.count { Thread.sleep(forTimeInterval: 0.25) }   // under 300 sends a minute
        }
        NSLog("✅ [HistorySync] Sent \(rows.count) message(s) in \(parts.count) part(s) to \(device)")
    }
}
