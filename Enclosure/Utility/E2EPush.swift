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
              let env = try? E2ECrypto.seal(plain, aad: aad(from: me, to: to, modelId: modelId),
                                            sender: mine, receiverPublic: theirs),
              let sealed = LocalMessageStore.json(env), sealed.count <= 2500 else {   // pushes are limited to 4 KB
            NSLog("ℹ️ [E2E] Push to \(to) sent without content")
            return
        }
        req["e2e"] = sealed
    }
}
