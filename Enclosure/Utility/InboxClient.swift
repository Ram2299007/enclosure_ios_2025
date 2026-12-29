import Foundation
import UIKit

extension Notification.Name {
    /// Posted after the local history changed. userInfo: "chatUids", "changed", "removed" ([String]).
    static let inboxUpdated = Notification.Name("InboxClient.inboxUpdated")
    /// Posted after a group's history on the phone changed. userInfo: "groupId", "modelId".
    static let groupHistoryUpdated = Notification.Name("ChatSync.groupHistoryUpdated")
    /// Someone is typing to me (chat list). userInfo: "from" (String), "on" (Bool). Main thread.
    static let inboxTyping = Notification.Name("InboxClient.typing")
}

/// The user's message inbox on the realtime server (roadmap #16, store-and-forward).
/// Same protocol and behaviour as Android Utils/InboxClient:
/// - sending: saved locally as pending, then sent; "sent" marks it stored on the server;
///   pending messages are resent after every reconnect (the server ignores duplicates);
/// - receiving: each item is stored locally first and only then acknowledged, after which
///   the server deletes it; "delivered" receipts, reactions and deletes are applied too.
/// Authenticated with the session token from OTP login (UserDefaults "SESSION_TOKEN").
final class InboxClient {
    static let shared = InboxClient()

    private static let url = URL(string: "wss://turn.enclosuremessenger.com/ws/call")!
    private let queue = DispatchQueue(label: "InboxClient")
    private let session = URLSession(configuration: .default)
    private let store = LocalMessageStore.shared

    // queue state
    private var task: URLSessionWebSocketTask?
    private var isOpen = false
    private var connecting = false
    private var attempt = 0
    private var myUid = ""
    private var pingTimer: DispatchSourceTimer?

    // MARK: online / last seen (call-signal presence.js), queue state
    private var front = false                // the app is active (in front)
    private var watching: String?            // uid whose presence the open chat wants
    private var presenceHandler: ((String, Bool, Int64) -> Void)?
    private var lastSeenHandler: ((Bool) -> Void)?
    private var pendingShow: Bool?           // a setting change made while offline
    /// My "Last seen and online" setting as last heard from the server (main thread; nil = not known yet).
    private(set) var lastSeenShow: Bool?

    private init() {
        // "online" for others while the app is active (same as Android's started screens)
        let nc = NotificationCenter.default
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in self?.setForeground(true) }
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [weak self] _ in self?.setForeground(false) }
        DispatchQueue.main.async { [weak self] in
            if UIApplication.shared.applicationState == .active { self?.setForeground(true) }
        }
    }

    /// The app came to the front (true) or went to the background (false).
    func setForeground(_ fg: Bool) {
        queue.async {
            self.front = fg
            if fg { self.connectIfNeeded() }
            if self.isOpen { self.sendPlain(["t": "state", "fg": fg]) }
        }
    }

    /// Presence of `uid` for `handler` (main thread: uid, online, last ms or 0) until watch(nil, nil).
    func watch(_ uid: String?, _ handler: ((String, Bool, Int64) -> Void)?) {
        queue.async {
            self.presenceHandler = handler
            if uid == self.watching { return }
            self.watching = uid
            if self.isOpen { self.sendWatch() }
        }
    }

    /// Asks for my setting (show == nil) or changes it; the answer goes to `handler` (main thread).
    func lastSeen(_ show: Bool?, _ handler: @escaping (Bool) -> Void) {
        queue.async {
            self.lastSeenHandler = handler
            if let show = show { self.pendingShow = show }
            self.connectIfNeeded()
            guard self.isOpen else { return }   // sent after the connect
            if let show = show { self.pendingShow = nil; self.sendPlain(["t": "lastseen", "show": show]) }
            else { self.sendPlain(["t": "lastseen"]) }
        }
    }

    /// Tells the other user's devices that I am typing to them (shown in their chat list).
    func typing(to uid: String, on: Bool) {
        guard !uid.isEmpty else { return }
        queue.async {
            guard self.isOpen else { return }
            self.sendPlain(["t": "typing", "to": uid, "on": on])
        }
    }

    private func sendWatch() {
        sendPlain(["t": "watch", "uid": watching.map { $0 as Any } ?? NSNull()])
    }

    /// A frame that is not a message (never sealed). Queue only.
    private func sendPlain(_ obj: [String: Any]) {
        guard let task = task, let frame = LocalMessageStore.json(obj) else { return }
        task.send(.string(frame)) { _ in }
    }

    /// Connect if logged in and not connected yet. Cheap to call often.
    func start() {
        queue.async { self.connectIfNeeded() }
    }

    /// Logout / account deleted: close the socket. It does not come back by itself, because
    /// connectIfNeeded needs a session token and the caller has removed it.
    func stop() {
        queue.async {
            self.task?.cancel(with: .goingAway, reason: nil)
            self.task = nil
            self.isOpen = false
            self.connecting = false
            self.attempt = 0
            self.pingTimer?.cancel()
            self.pingTimer = nil
        }
    }

    /// Send a 1:1 message (its dictionary with Firebase/Android field names) through the inbox.
    func sendMessage(_ body: [String: Any]) {
        guard let modelId = body["modelId"] as? String, !modelId.isEmpty,
              let to = body["receiverUid"] as? String, !to.isEmpty else { return }
        var b = body
        let ts = (b["timestamp"] as? Int64) ?? Int64(Date().timeIntervalSince1970 * 1000)
        b["timestamp"] = ts
        let from = b["uid"] as? String ?? ""
        queue.async {
            self.store.put(chatUid: to, modelId: modelId, fromUid: from, ts: ts,
                           status: LocalMessageStore.statusPending, body: b)
            self.connectIfNeeded()
            if self.isOpen { self.sendFrame(modelId: modelId, to: to, body: b) }
        }
    }

    /// Event about an existing message ("reaction" or "delete"); body must contain "modelId".
    func sendEvent(to: String, kind: String, body: [String: Any]) {
        guard !to.isEmpty else { return }
        let id = "\(kind.prefix(2)):\(body["modelId"] as? String ?? ""):\(Int64(Date().timeIntervalSince1970 * 1000))"
        guard let frame = LocalMessageStore.json(["t": "send", "id": id, "to": to, "kind": kind, "body": body]) else { return }
        queue.async {
            // Kept until the server answers "sent", so it survives the app being closed.
            self.store.addEvent(id: id, frame: frame)
            self.connectIfNeeded()
            if self.isOpen { self.sendRaw(frame) }
        }
    }

    /// Web phase 2: sends a frame that is already complete (history for one of my browsers,
    /// HistorySync). Kept until the server answers "sent", like events. Its id must start "sy:".
    func sendPrepared(id: String, frame: String) {
        guard id.hasPrefix("sy:") else { return }
        queue.async {
            self.store.addEvent(id: id, frame: frame)
            self.connectIfNeeded()
            if self.isOpen { self.sendRaw(frame) }
        }
    }

    // MARK: - Connection (queue)

    /// My group message sent from Enclosure Web: the copy for my devices is a 1:1 message
    /// (forwaredKey groupKey + groupId). Also keep it in this phone's group history, where the
    /// group screen reads my messages from.
    private func saveWebGroupCopy(_ body: [String: Any], id: String, ts: Int64) {
        let groupId = body["groupId"] as? String ?? (body["groupId"] as? NSNumber)?.stringValue ?? ""
        guard !groupId.isEmpty, body["forwaredKey"] as? String == "groupKey" else { return }
        var b = body
        let modelId = (b["modelId"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? id
        b["receiverUid"] = groupId
        if b["createdBy"] == nil { b["createdBy"] = "" }
        if let d = b["currentDate"] as? String, d.hasPrefix(":") { b["currentDate"] = String(d.dropFirst()) }
        for k in ["imageWidth", "imageHeight", "aspectRatio"] {
            if let n = b[k] as? NSNumber { b[k] = n.stringValue }
        }
        b["active"] = 1
        ChatSync.groupMessageSaved(groupId: groupId, modelId: modelId, body: b, ts: ts)
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .groupHistoryUpdated, object: nil,
                                            userInfo: ["groupId": groupId, "modelId": modelId])
        }
    }

    private func connectIfNeeded() {
        guard !isOpen, !connecting else { return }
        let token = UserDefaults.standard.string(forKey: "SESSION_TOKEN") ?? ""
        myUid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        guard !token.isEmpty, !myUid.isEmpty else {
            NSLog("⚠️ [Inbox] No session token yet (log in again to get one)")
            return
        }
        connecting = true
        var request = URLRequest(url: Self.url)
        request.setValue(token, forHTTPHeaderField: "X-Enclosure-Session")
        let t = session.webSocketTask(with: request)
        task = t
        t.resume()
        // No "opened" callback: the first frame is the subscription.
        t.send(.string("{\"t\":\"inbox\"}")) { [weak self] error in
            self?.queue.async {
                guard let self = self, t === self.task else { return }
                if error != nil { self.lost(t); return }
                self.connecting = false
                self.isOpen = true
                self.attempt = 0
                for (modelId, to, body) in self.store.pending(myUid: self.myUid) {
                    self.sendFrame(modelId: modelId, to: to, body: body)
                }
                for frame in self.store.pendingEvents() { self.sendRaw(frame) }
                self.startPing(t)
                // online / last seen: the server forgot both with the old socket
                if self.front { self.sendPlain(["t": "state", "fg": true]) }
                if self.watching != nil { self.sendWatch() }
                if let show = self.pendingShow { self.sendPlain(["t": "lastseen", "show": show]); self.pendingShow = nil }
                else { self.sendPlain(["t": "lastseen"]) }
                NSLog("✅ [Inbox] Connected")
                E2EKeys.publishIfNeeded()   // #18: keep our public key on the server
                PendingResender.resendAll()   // messages written offline that never reached the inbox
                self.queue.asyncAfter(deadline: .now() + 70) { [weak self] in
                    guard let self = self, t === self.task, self.isOpen else { return }
                    PendingResender.resendAll()   // ones that were under a minute old just now
                }
            }
        }
        receive(t)
    }

    private func receive(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self] result in
            self?.queue.async {
                guard let self = self, t === self.task else { return }
                switch result {
                case .success(let message):
                    switch message {
                    case .string(let s): self.onServerMessage(s)
                    case .data(let d): if let s = String(data: d, encoding: .utf8) { self.onServerMessage(s) }
                    @unknown default: break
                    }
                    self.receive(t)
                case .failure:
                    self.lost(t)
                }
            }
        }
    }

    private func startPing(_ t: URLSessionWebSocketTask) {
        pingTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 25, repeating: 25)
        timer.setEventHandler { [weak self] in
            t.sendPing { error in
                guard error != nil else { return }
                self?.queue.async { self?.lost(t) }
            }
        }
        timer.resume()
        pingTimer = timer
    }

    private func lost(_ t: URLSessionWebSocketTask) {
        guard t === task else { return }
        t.cancel(with: .goingAway, reason: nil)
        task = nil
        isOpen = false
        connecting = false
        pingTimer?.cancel()
        pingTimer = nil
        let delay = min(Double(1 << min(attempt, 4)), 15.0)
        attempt += 1
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.connectIfNeeded() }
    }

    private func sendFrame(modelId: String, to: String, body: [String: Any]) {
        guard let frame = LocalMessageStore.json(["t": "send", "id": modelId, "to": to, "kind": "msg", "body": body]) else { return }
        sendRaw(frame)
    }

    /// #18b: every frame goes out end-to-end encrypted (E2EFrames). Queue only.
    private func sendRaw(_ frame: String) {
        guard let task = task else { return }
        do {
            task.send(.string(try E2EFrames.seal(myUid: myUid, frame: frame))) { _ in }
        } catch {
            scheduleResend()   // receiver's key unknown right now: it stays pending
        }
    }

    private var resendScheduled = false
    private var republishedKey = false   // key put back on the server this run (stale key seen)
    private var askedRetry = Set<String>()   // #18b-2 (queue)
    private var resent = Set<String>()

    private func scheduleResend() {
        guard !resendScheduled else { return }
        resendScheduled = true
        queue.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self = self else { return }
            self.resendScheduled = false
            guard self.isOpen, self.task != nil else { return }   // reconnect resends everything anyway
            for (modelId, to, body) in self.store.pending(myUid: self.myUid) {
                self.sendFrame(modelId: modelId, to: to, body: body)
            }
            for frame in self.store.pendingEvents() { self.sendRaw(frame) }
        }
    }

    // MARK: - Incoming (queue)

    private func onServerMessage(_ text: String) {
        guard let m = LocalMessageStore.dict(text) else { return }
        switch m["t"] as? String {
        case "sent":
            if let id = m["id"] as? String {
                if id.hasPrefix("re:") || id.hasPrefix("de:") || id.hasPrefix("ca:") || id.hasPrefix("ed:")
                    || id.hasPrefix("sy:") { store.removeEvent(id: id) }
                else {
                    store.setStatus(modelId: id, status: LocalMessageStore.statusSent)
                    onSent(id)
                }
            }
        case "deliver":
            onDeliver(m["items"] as? [[String: Any]] ?? [])
        case "presence":
            guard let uid = m["uid"] as? String, uid == watching, let h = presenceHandler else { break }
            let online = (m["online"] as? Bool) ?? false
            let last = (m["last"] as? NSNumber)?.int64Value ?? 0
            DispatchQueue.main.async { h(uid, online, last) }
        case "typing":
            guard let from = m["from"] as? String, !from.isEmpty else { break }
            let on = (m["on"] as? Bool) ?? false
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .inboxTyping, object: nil, userInfo: ["from": from, "on": on])
            }
        case "lastseen":
            let show = (m["show"] as? Bool) ?? true
            let h = lastSeenHandler
            DispatchQueue.main.async {
                self.lastSeenShow = show
                h?(show)
            }
        case "error":
            NSLog("⚠️ [Inbox] Server error: \(m["error"] ?? "?") \(m["id"] ?? "")")
        default:
            break
        }
    }

    /// The server has our message: no longer pending; the open chat stops its progress.
    private func onSent(_ modelId: String) {
        guard let chat = store.chatOf(modelId: modelId) else { return }
        _ = DatabaseHelper.shared.removePendingMessage(modelId: modelId, receiverUid: chat)
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .inboxUpdated, object: nil,
                                            userInfo: ["chatUids": [chat], "sent": [modelId]])
        }
    }

    private func onDeliver(_ items: [[String: Any]]) {
        var ack: [String] = []
        var chats = Set<String>(), changed = Set<String>(), removed = Set<String>()
        for it in items {
            guard let id = it["id"] as? String else { continue }
            let from = it["from"] as? String ?? ""
            let kind = it["kind"] as? String ?? ""
            var body = it["body"] as? [String: Any] ?? [:]
            // Web phase 2: "to" is set on a copy of my own message sent from Enclosure Web; it
            // belongs to the chat with that person and shows as sent by me.
            let peer = it["to"] as? String ?? ""
            let mine = !peer.isEmpty && from == myUid
            let chat = mine ? peer : from
            switch E2EFrames.open(myUid: myUid, from: from, to: mine ? peer : myUid, id: id, body: body) {   // #18b
            case .body(let b): body = b
            case .notNow:
                NSLog("⚠️ [E2E] Sender key unknown right now; \(id) comes again later")
                continue   // not acked
            case .undecryptable where mine:
                NSLog("🚫 [E2E] Dropped my own \(kind) \(id) from another device: cannot decrypt")
                ack.append(id)
                continue
            case .undecryptable:
                NSLog("🚫 [E2E] Dropped \(kind) \(id) from \(from): cannot decrypt")
                // #18b-2: probably sealed for our old key (new phone / reinstall): ask the
                // sender to seal it again for the key we have now.
                let wrongKey = E2EKeys.sealedForOtherKey(body)
                if wrongKey, kind != "msg", !republishedKey {
                    // Not a message (edit, reaction...): nothing to ask again, but the server
                    // still hands senders a stale key of ours: put ours back once.
                    republishedKey = true
                    NSLog("⚠️ [E2E] \(kind) \(id) was sealed for another key of ours: publishing our key again")
                    E2EKeys.republishNow {}
                }
                if kind == "msg", askedRetry.insert(id).inserted {
                    let askAgain = { [weak self] in
                        self?.sendEvent(to: from, kind: "retry", body: ["modelId": id])
                    }
                    if wrongKey {
                        republishedKey = true
                        // The server gave the sender a key that isn't ours (stale after another
                        // login): put ours back first, then ask for the message again.
                        NSLog("⚠️ [E2E] \(id) was sealed for another key of ours: publishing our key again")
                        E2EKeys.republishNow { DispatchQueue.main.async { askAgain() } }
                    } else {
                        askAgain()
                    }
                }
                ack.append(id)
                continue
            }
            switch kind {
            case "msg":
                var ts = (body["timestamp"] as? NSNumber)?.int64Value ?? 0
                if ts <= 0 { ts = (it["ts"] as? NSNumber)?.int64Value ?? Int64(Date().timeIntervalSince1970 * 1000) }
                if OfficialAccount.is(from) {   // sent by the server: show it in this phone's time zone
                    let f = DateFormatter()
                    f.dateFormat = "hh:mm a"
                    body["time"] = f.string(from: Date(timeIntervalSince1970: Double(ts) / 1000))
                }
                store.put(chatUid: chat, modelId: id, fromUid: from, ts: ts,
                          status: mine ? LocalMessageStore.statusSent : LocalMessageStore.statusReceived, body: body)
                chats.insert(chat)
                if mine { saveWebGroupCopy(body, id: id, ts: ts) }
            case "delivered":
                if let mid = body["id"] as? String { store.setStatus(modelId: mid, status: LocalMessageStore.statusDelivered) }
            case "reaction":
                let mid = body["modelId"] as? String ?? ""
                let emojis = body["emojiModel"] as? [[String: String]] ?? []
                if chat != myUid {   // their reaction changed: chat list line "Reacted 👍 to …"
                    let before = ChatSync.reactions(otherUid: chat, modelId: mid).first { $0.name == chat }?.emoji
                    let after = ReactionNotes.emojiOf(emojis, chat)
                    if before != after { ReactionNotes.note(chat: chat, mine: false, modelId: mid, emoji: after) }
                }
                if store.setReactions(chatUid: chat, modelId: mid, emojiModel: emojis,
                                      emojiCount: body["emojiCount"] as? String ?? "") {
                    chats.insert(chat); changed.insert(mid)
                }
            case "edit":
                // the sender edited a text message (end-to-end encrypted like the message itself)
                let mid = body["modelId"] as? String ?? "", text = body["message"] as? String ?? ""
                let live = (body["live"] as? Bool ?? false) && LocationBubble.isLive(text)   // live location moved / ended
                if !mid.isEmpty, !text.isEmpty,
                   live ? store.setLiveText(chatUid: chat, modelId: mid, text: text) : store.editText(chatUid: chat, modelId: mid, text: text) {
                    chats.insert(chat); changed.insert(mid)
                }
            case "retry":
                // #18b-2: the receiver couldn't decrypt our message; seal it again once.
                let mid = body["modelId"] as? String ?? ""
                if let own = store.ownMessage(chatUid: from, modelId: mid, myUid: myUid), resent.insert(mid).inserted {
                    E2EKeys.forget(from)
                    NSLog("🔁 [E2E] Re-sending \(mid) to \(from) for their new key")
                    if isOpen { sendFrame(modelId: mid, to: from, body: own) }
                }
            case "delete":
                let mid = body["modelId"] as? String ?? ""
                store.delete(chatUid: chat, modelId: mid)
                chats.insert(chat); removed.insert(mid)
            case "call":
                // #16h-2: call cancel/decline; not stored, the call code acts on it
                let info: [String: Any] = ["from": from, "type": body["type"] as? String ?? "",
                                           "video": body["video"] as? Bool ?? false,
                                           "roomId": body["roomId"] as? String ?? "",
                                           "ts": (it["ts"] as? NSNumber)?.int64Value ?? Int64(Date().timeIntervalSince1970 * 1000)]
                NSLog("📞 [Inbox] call signal \(info["type"] ?? "") from \(from) room \(info["roomId"] ?? "")")
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .callSignal, object: nil, userInfo: info)
                }
                if body["reason"] as? String == "calls_off" {   // the callee turned this kind of call off (server/php-calls)
                    let video = body["video"] as? Bool ?? false
                    ChatCacheManager.shared.fetchChats { chats in
                        let name = chats.first(where: { $0.uid == from })?.fullName ?? ""
                        DispatchQueue.main.async {
                            Constant.showToast(message: "\(name.isEmpty ? "This person" : name) has turned off \(video ? "video" : "voice") calls.")
                        }
                    }
                }
            default:
                break   // unknown kinds are acknowledged and ignored
            }
            ack.append(id)   // only after it is stored
        }
        if !ack.isEmpty, let frame = LocalMessageStore.json(["t": "ack", "ids": ack]) {
            task?.send(.string(frame)) { _ in }
        }
        if !chats.isEmpty {
            let info: [String: Any] = ["chatUids": Array(chats), "changed": Array(changed), "removed": Array(removed)]
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .inboxUpdated, object: nil, userInfo: info)
            }
            NSLog("📥 [Inbox] Stored \(items.count) item(s) for \(chats)")
        }
    }
}

/// Reactions and deletes on existing 1:1 messages (roadmap #16c), same as Android ChatSync.
/// Since #16g-2 nothing is written to Firebase "chats": the history lives on the phones.
enum ChatSync {
    /// Our reaction list for a message changed (the full list after the change).
    static func reactionsChanged(otherUid: String, modelId: String, emojis: [[String: String]], emojiCount: String) {
        guard !otherUid.isEmpty, !modelId.isEmpty else { return }
        ReactionNotes.note(chat: otherUid, mine: true, modelId: modelId,
                           emoji: ReactionNotes.emojiOf(emojis, UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""))
        if LocalMessageStore.shared.setReactions(chatUid: otherUid, modelId: modelId, emojiModel: emojis, emojiCount: emojiCount) {
            NotificationCenter.default.post(name: .inboxUpdated, object: nil,
                                            userInfo: ["chatUids": [otherUid], "changed": [modelId], "removed": []])
        }
        InboxClient.shared.sendEvent(to: otherUid, kind: "reaction",
                                     body: ["modelId": modelId, "emojiModel": emojis, "emojiCount": emojiCount])
    }

    /// The reactions on a message, from the phone's own history (empty entries left out).
    static func reactions(otherUid: String, modelId: String) -> [EmojiModel] {
        guard let body = LocalMessageStore.shared.getMessage(chatUid: otherUid, modelId: modelId),
              let list = body["emojiModel"] as? [[String: Any]] else { return [] }
        return list.compactMap { d in
            let name = d["name"] as? String ?? "", emoji = d["emoji"] as? String ?? ""
            return name.isEmpty || emoji.isEmpty ? nil : EmojiModel(name: name, emoji: emoji)
        }
    }

    // MARK: Groups (#16g-3): our group messages live on the phone too, under "grp:<groupId>"

    static func groupChat(_ groupId: String) -> String { "grp:" + groupId }

    /// WhatsApp model: the server keeps no message text, so the chat list preview comes from
    /// this phone's history. Text of the newest message with this user, or nil when the newest
    /// one is not a text message (the list then shows Photo/Video/... from dataType).
    static func lastTextPreview(_ otherUid: String) -> String? {
        guard let last = LocalMessageStore.shared.page(chatUid: otherUid, limit: 1).first,
              (last["dataType"] as? String) == "Text" else { return nil }
        return last["message"] as? String
    }

    /// Same as lastTextPreview for a group (our own group history on this phone).
    static func groupLastTextPreview(_ groupId: String) -> String? {
        guard let last = LocalMessageStore.shared.page(chatUid: groupChat(groupId), limit: 1).first,
              (last["dataType"] as? String) == "Text" else { return nil }
        return last["message"] as? String
    }

    private static let keyLock = NSLock()
    private static var lastKeyTime: Int64 = 0
    private static var lastKeyRandom = [Int](repeating: 0, count: 12)

    /// #16h-4: a new message id made on the phone, same 20-char time-ordered format as the
    /// Firebase push keys used before (same as Android ChatSync.newKey).
    static func newKey() -> String {
        let chars = Array("-0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ_abcdefghijklmnopqrstuvwxyz")
        keyLock.lock(); defer { keyLock.unlock() }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let sameMs = now == lastKeyTime
        lastKeyTime = now
        var id = [Character](repeating: "-", count: 20)
        var t = now
        for i in stride(from: 7, through: 0, by: -1) {
            id[i] = chars[Int(t % 64)]
            t /= 64
        }
        if !sameMs {
            for i in 0..<12 { lastKeyRandom[i] = Int.random(in: 0..<64) }
        } else {
            var i = 11
            while i >= 0 && lastKeyRandom[i] == 63 { lastKeyRandom[i] = 0; i -= 1 }
            if i >= 0 { lastKeyRandom[i] += 1 }
        }
        for i in 0..<12 { id[8 + i] = chars[lastKeyRandom[i]] }
        return String(id)
    }

    /// Firebase push keys carry their creation time (ms) in the first 8 characters.
    static func pushKeyTime(_ key: String) -> Int64? {
        let chars = Array("-0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ_abcdefghijklmnopqrstuvwxyz")
        let k = Array(key)
        guard k.count >= 8 else { return nil }
        var t: Int64 = 0
        for c in k[0..<8] {
            guard let v = chars.firstIndex(of: c) else { return nil }
            t = t * 64 + Int64(v)
        }
        return (t > 1_400_000_000_000 && t < 4_000_000_000_000) ? t : nil
    }

    /// A group message of ours (sent, or imported from the old Firebase copy). Firebase field names.
    static func groupMessageSaved(groupId: String, modelId: String, body: [String: Any], ts: Int64) {
        guard !groupId.isEmpty, !modelId.isEmpty else { return }
        var b = body
        b["modelId"] = modelId
        b["timestamp"] = ts
        LocalMessageStore.shared.put(chatUid: groupChat(groupId), modelId: modelId,
                                     fromUid: b["uid"] as? String ?? "", ts: ts,
                                     status: LocalMessageStore.statusSent, body: b)
    }

    static func groupHas(groupId: String, modelId: String) -> Bool {
        LocalMessageStore.shared.getMessage(chatUid: groupChat(groupId), modelId: modelId) != nil
    }

    static func groupMessageDeleted(groupId: String, modelId: String) {
        LocalMessageStore.shared.delete(chatUid: groupChat(groupId), modelId: modelId)
    }

    static func groupCleared(groupId: String) {
        LocalMessageStore.shared.clearChat(chatUid: groupChat(groupId))
    }

    static func groupReactions(groupId: String, modelId: String) -> [EmojiModel] {
        reactions(otherUid: groupChat(groupId), modelId: modelId)
    }

    /// Our own reactions on our own group message (they stay on this phone, as before).
    static func groupReactionsChanged(groupId: String, modelId: String, emojis: [EmojiModel]) {
        let list = emojis.isEmpty ? [["name": "", "emoji": ""]] : emojis.map { ["name": $0.name, "emoji": $0.emoji] }
        LocalMessageStore.shared.setReactions(chatUid: groupChat(groupId), modelId: modelId,
                                              emojiModel: list, emojiCount: emojis.isEmpty ? "" : String(emojis.count))
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .groupHistoryUpdated, object: nil,
                                            userInfo: ["groupId": groupId, "modelId": modelId])
        }
    }

    /// The user cleared a whole chat: its history goes from the phone too.
    static func chatCleared(otherUid: String) {
        LocalMessageStore.shared.clearChat(chatUid: otherUid)
    }

    static func deletedLocally(otherUid: String, modelId: String) {
        LocalMessageStore.shared.delete(chatUid: otherUid, modelId: modelId)
    }

    /// We deleted our own message for everyone: the other person's phone removes it too.
    static func deletedForEveryone(otherUid: String, modelId: String) {
        deletedLocally(otherUid: otherUid, modelId: modelId)
        InboxClient.shared.sendEvent(to: otherUid, kind: "delete", body: ["modelId": modelId])
    }
}


/// Who is typing to me right now, for the chat list (from InboxClient "typing" frames).
/// Hidden 6 s after the last frame, like the bubble in the chat. Main thread.
final class ChatListTyping: ObservableObject {
    static let shared = ChatListTyping()
    @Published private(set) var uids: Set<String> = []
    private var hide: [String: DispatchWorkItem] = [:]

    private init() {
        NotificationCenter.default.addObserver(forName: .inboxTyping, object: nil, queue: .main) { [weak self] n in
            guard let from = n.userInfo?["from"] as? String else { return }
            self?.set(from, (n.userInfo?["on"] as? Bool) ?? false)
        }
    }

    private func set(_ uid: String, _ on: Bool) {
        hide.removeValue(forKey: uid)?.cancel()
        if on {
            let work = DispatchWorkItem { [weak self] in self?.set(uid, false) }
            hide[uid] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
            if !uids.contains(uid) { uids.insert(uid) }
        } else if uids.contains(uid) {
            uids.remove(uid)
        }
    }
}
