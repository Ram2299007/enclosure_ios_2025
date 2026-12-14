import Foundation

/// #18f-2: tells the user when a contact's encryption key changed (new phone or reinstall),
/// like WhatsApp's "security code changed". The first key we see for a contact is trusted
/// silently; a different key later marks the chat until the user opens the notice.
/// Same rule as Android Utils/KeyChangeNotice.java.
enum KeyChangeNotice {
    private static var defaults: UserDefaults { E2EKeys.shared ?? .standard }

    /// Called for every key fetched from the server.
    static func seen(_ uid: String, keyId: String) {
        guard !uid.isEmpty, uid != Constant.SenderIdMy else { return }   // own key: changes at every new login
        let d = defaults
        let known = d.string(forKey: "e2e_known_" + uid)
        if known == keyId { return }
        d.set(keyId, forKey: "e2e_known_" + uid)
        if known != nil {
            NSLog("ℹ️ [E2E] Key of \(uid) changed to \(keyId)")
            d.set(Date().timeIntervalSince1970, forKey: "e2e_changed_" + uid)
        }
    }

    /// Never for your own "(You)" chat: your own key changes when you log in again.
    static func changed(_ uid: String) -> Bool {
        uid != Constant.SenderIdMy && defaults.object(forKey: "e2e_changed_" + uid) != nil
    }

    static func clear(_ uid: String) { defaults.removeObject(forKey: "e2e_changed_" + uid) }

    /// Re-checks the contact's key with the server, then reports whether it changed. Completion on main.
    static func refresh(_ uid: String, completion: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            E2EKeys.forget(uid)
            _ = try? E2EKeys.publicKey(of: uid)
            let c = changed(uid)
            DispatchQueue.main.async { completion(c) }
        }
    }
}
