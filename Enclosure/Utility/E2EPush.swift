import Foundation

/// End-to-end encrypted chat pushes (#18c). Same rules as Android Utils/E2EPush.java.
///
/// The send_notification_api request carries the message content in plain fields, which
/// PHP copies into the FCM/APNs payload. The sender now moves those fields into one "e2e"
/// field sealed for the receiver and leaves a generic "New message" in their place; the
/// receiving phone opens it. Nothing is sent in plain: if the receiver's key isn't known
/// yet, the content is left out (the message itself still arrives through the inbox).
enum E2EPush {
    static let generic = "New message"

    /// Request fields with message content, and the data keys PHP turns them into.
    static let fields: [(String, String)] = [
        ("body", "body"), ("message", "messagePower"), ("document", "documentPower"),
        ("extension", "extensionPower"), ("name", "namepower"), ("phone", "phonePower"),
        ("miceTiming", "miceTimingPower"), ("micPhoto", "micPhotoPower"),
        ("replytextData", "replytextDataPower"), ("replyOldData", "replyOldDataPower"),
        ("caption", "captionPower"), ("thumbnail", "thumbnailPower"), ("fileName", "fileNamePower"),
        ("fileNameThumbnail", "fileNameThumbnailPower"), ("docSize", "docSizePower"),
    ]

    static func aad(from: String, to: String, modelId: String) -> Data {
        E2ECrypto.aad(from: from, to: to, id: "push:" + modelId)
    }

    /// Seals the content fields of a send_notification_api request in place. On the main
    /// thread only a cached key is used (no network).
    static func seal(_ req: inout [String: Any]) {
        let me = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        let to = req["receiverUid"] as? String ?? ""
        let modelId = req["modelId"] as? String ?? ""
        var inner: [String: String] = [:]
        for (field, _) in fields where req[field] != nil {
            inner[field] = req[field] as? String ?? "\(req[field]!)"
            req[field] = ""
        }
        req["body"] = generic
        if req["message"] != nil { req["message"] = generic }
        guard !me.isEmpty, !to.isEmpty, !modelId.isEmpty, let mine = E2EKeys.myPrivateKey() else { return }
        let theirs: Data?
        if Thread.isMainThread { theirs = E2EKeys.cachedPublicKey(of: to) }
        else { theirs = try? E2EKeys.publicKey(of: to) }
        guard let theirs = theirs,
              let plain = LocalMessageStore.json(inner).map({ Data($0.utf8) }),
              var env = try? E2ECrypto.seal(plain, aad: aad(from: me, to: to, modelId: modelId),
                                            sender: mine, receiverPublic: theirs) else {
            NSLog("ℹ️ [E2E] Push to \(to) sent without content")
            return
        }
        env["f"] = me   // sender uid (bound by the AAD; group pushes carry no sender field)
        guard let sealed = LocalMessageStore.json(env), sealed.count <= 2500 else {   // pushes are limited to 4 KB
            NSLog("ℹ️ [E2E] Push to \(to) sent without content (too long)")
            return
        }
        req["e2e"] = sealed
    }

    /// #18d: seals an end_notification_api_group request: the content fields are blanked and
    /// each member gets its own "e2e" (PHP sends one push per member). Off the main thread
    /// the members' keys are fetched; on the main thread only cached keys are used.
    static func sealGroup(_ req: inout [String: Any]) {
        let me = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        let modelId = req["modelId"] as? String ?? ""
        var inner: [String: String] = [:]
        for (field, _) in fields where req[field] != nil {
            inner[field] = req[field] as? String ?? "\(req[field]!)"
            req[field] = ""
        }
        req["body"] = generic
        if req["message"] != nil { req["message"] = generic }
        guard var members = req["group_members"] as? [[String: Any]], !me.isEmpty, !modelId.isEmpty,
              let mine = E2EKeys.myPrivateKey(),
              let plain = LocalMessageStore.json(inner).map({ Data($0.utf8) }) else { return }
        let uids = members.compactMap { $0["friend_id"].map { "\($0)" } }.filter { !$0.isEmpty }
        if !Thread.isMainThread { E2EKeys.fetch(uids) }
        var count = 0
        for i in members.indices {
            let uid = members[i]["friend_id"].map { "\($0)" } ?? ""
            guard !uid.isEmpty, let theirs = E2EKeys.cachedPublicKey(of: uid),
                  var env = try? E2ECrypto.seal(plain, aad: aad(from: me, to: uid, modelId: modelId),
                                                sender: mine, receiverPublic: theirs) else { continue }
            env["f"] = me
            if let sealed = LocalMessageStore.json(env), sealed.count <= 2500 {
                members[i]["e2e"] = sealed
                count += 1
            }
        }
        req["group_members"] = members
        NSLog("🔐 [E2E] Group push \(modelId): content sealed for \(count)/\(members.count)")
    }
}

// MARK: - #19c call invites (same rules as Android E2EPush.sealCall / openCall)
extension E2EPush {
    /// Call push fields that say who is calling and where to join (the call room id).
    static let callFields = ["name", "photo", "phone", "roomId", "user_nameKey", "senderPhone"]

    static func callAad(from: String, to: String, cid: String) -> Data {
        E2ECrypto.aad(from: from, to: to, id: "call:" + cid)
    }

    /// Seals a call push for `to` in place: those fields go into "e2c" (with a random "cid"
    /// bound by the AAD). Returns false when it can't (no key): the push must then not be
    /// sent; an invite is useless without its room and we never send it in plain.
    /// Blocking (may fetch the key): call off the main thread.
    static func sealCall(_ payload: inout [String: Any], to: String) -> Bool {
        let me = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        guard !me.isEmpty, !to.isEmpty, let mine = E2EKeys.myPrivateKey(),
              let theirs = E2EKeys.cachedPublicKey(of: to) ?? (try? E2EKeys.publicKey(of: to)) else {
            NSLog("⚠️ [E2E] No key for \(to): call push not sent")
            return false
        }
        var inner: [String: String] = [:]
        for f in callFields where payload[f] != nil {
            inner[f] = payload[f] as? String ?? "\(payload[f]!)"
            payload.removeValue(forKey: f)
        }
        var rnd = [UInt8](repeating: 0, count: 12)
        _ = SecRandomCopyBytes(kSecRandomDefault, rnd.count, &rnd)
        let cid = rnd.map { String(format: "%02x", $0) }.joined()
        guard let plain = LocalMessageStore.json(inner).map({ Data($0.utf8) }),
              var env = try? E2ECrypto.seal(plain, aad: callAad(from: me, to: to, cid: cid),
                                            sender: mine, receiverPublic: theirs) else { return false }
        env["f"] = me
        guard let sealed = LocalMessageStore.json(env) else { return false }
        payload["cid"] = cid
        payload["e2c"] = sealed
        return true
    }

    /// Same for an FCM v1 body: seals body["message"]["data"].
    static func sealCallFcm(_ body: inout [String: Any], to: String) -> Bool {
        guard var message = body["message"] as? [String: Any], var data = message["data"] as? [String: Any],
              sealCall(&data, to: to) else { return false }
        message["data"] = data
        body["message"] = message
        return true
    }

    /// Opens "e2c" of a received call push into the usual keys. Without "e2c" it returns the
    /// push unchanged; if it can't be opened, "roomId" is left out. The caller's uid (proven
    /// by the AAD) fills "uid"/"incoming" when the push lacks them (Android VoIP pushes).
    /// The caller's key for a call push. A push can wake the app before its network is up
    /// (DNS fails for a moment), so a failed lookup is tried again, for at most ~4 s (this runs
    /// on the PushKit queue), instead of dropping the call. Android same (E2EPush.callerKey).
    private static func callerKey(from: String, keyId: String?) -> Data? {
        let started = Date()
        var wait: TimeInterval = 0
        while true {
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
            do {
                if let sk = keyId, !sk.isEmpty, let k = try E2EKeys.publicKey(of: from, keyId: sk) { return k }
                if let k = E2EKeys.cachedPublicKey(of: from) { return k }
                return try E2EKeys.publicKey(of: from)
            } catch {
                NSLog("⚠️ [E2E] Caller key lookup failed, trying again: \(error.localizedDescription)")
                wait = wait == 0 ? 0.7 : wait * 2
                if Date().timeIntervalSince(started) + wait > 4 {
                    return E2EKeys.cachedPublicKey(of: from)
                }
            }
        }
    }

    static func openCall(_ info: [AnyHashable: Any]) -> [AnyHashable: Any] {
        guard let e2c = info["e2c"] as? String, !e2c.isEmpty else { return info }
        var out = info
        out.removeValue(forKey: "e2c")
        out.removeValue(forKey: "roomId")
        out.removeValue(forKey: "e2cOpened")   // #21: only we may set it, after a real open
        let me = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        guard let envData = e2c.data(using: .utf8),
              let env = (try? JSONSerialization.jsonObject(with: envData)) as? [String: Any],
              let from = env["f"] as? String, !from.isEmpty, let cid = info["cid"] as? String,
              let mine = E2EKeys.myPrivateKey(),
              // Enclosure Web: a call from a browser is sealed with that browser's key ("sk")
              let theirs = callerKey(from: from, keyId: env["sk"] as? String),
              let plain = try? E2ECrypto.open(env, aad: callAad(from: from, to: me, cid: cid),
                                              receiver: mine, senderPublic: theirs),
              let inner = (try? JSONSerialization.jsonObject(with: plain)) as? [String: Any] else {
            NSLog("⚠️ [E2E] Could not open call push")
            return out
        }
        for f in callFields { if let v = inner[f] { out[f] = v } }
        // #21: the caller is who sealed it (proven by the AAD), not what the plain fields say.
        out["uid"] = from
        out["incoming"] = from
        out["e2cOpened"] = "1"
        NSLog("🔐 [E2E] Call push opened (from \(from))")
        return out
    }
}

// MARK: - #21 only sealed call pushes ring (server switch in chat_reset.json)
extension E2EPush {
    static let requireSealedCallsKey = "require_sealed_calls"
    static var requireSealedCalls: Bool { UserDefaults.standard.bool(forKey: requireSealedCallsKey) }

    /// After openCall: false for a sealed push that could not be opened, or (switch on) an unsealed one.
    static func callPushAcceptable(original: [AnyHashable: Any], opened: [AnyHashable: Any]) -> Bool {
        let sealed = !((original["e2c"] as? String) ?? "").isEmpty
        if sealed { return opened["e2cOpened"] as? String == "1" }
        return !requireSealedCalls
    }
}

