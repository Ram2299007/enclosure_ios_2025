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
