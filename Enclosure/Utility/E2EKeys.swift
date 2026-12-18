import CryptoKit
import Foundation
import Security

/// This phone's end-to-end key (#18) and the public keys of other users. Same behaviour
/// as Android Utils/E2EKeys.java.
///
/// The X25519 private key never leaves the phone: it is kept in the Keychain (this device
/// only, readable after first unlock so pushes can be decrypted later). The public key is
/// published to the server (set_e2e_key) whenever the inbox connects. Other users' public
/// keys come from get_e2e_keys and are cached for 10 minutes.
enum E2EKeys {
    private static let service = "com.enclosure.e2e"
    private static let account = "identity-x25519"
    private static let base = "https://confidential.enclosuremessenger.com/"
    private static let publishEvery: TimeInterval = 24 * 3600
    private static let peerTTL: TimeInterval = 600

    private static let lock = NSLock()
    private static var cachedKey: Curve25519.KeyAgreement.PrivateKey?
    private static var peerKeys: [String: Data] = [:]
    private static var peerFetchedAt: [String: Date] = [:]
    /// Web phase 2: each user's linked browsers, device ("w12") -> public key. Same lock.
    private static var deviceKeys: [String: [String: Data]] = [:]

    /// Shared with the Notification Service Extension (it opens encrypted pushes, #18c-2).
    /// An app group id works as a keychain access group for apps in that group.
    static let sharedGroup = "group.com.enclosure.data"
    static var shared: UserDefaults? { UserDefaults(suiteName: sharedGroup) }

    private static func keychainQuery(group: String?) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        if let group = group { q[kSecAttrAccessGroup as String] = group }
        return q
    }

    private static func readKey(group: String?) -> Curve25519.KeyAgreement.PrivateKey? {
        var q = keychainQuery(group: group)
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data)
    }

    private static func storeKey(_ key: Curve25519.KeyAgreement.PrivateKey) -> OSStatus {
        let q = keychainQuery(group: sharedGroup)
        SecItemDelete(q as CFDictionary)
        var add = q
        add[kSecValueData as String] = key.rawRepresentation
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil)
    }

    /// This phone's private key; made on first use. Nil only if the Keychain fails.
    static func myPrivateKey() -> Curve25519.KeyAgreement.PrivateKey? {
        lock.lock(); defer { lock.unlock() }
        if let k = cachedKey { return k }
        if let key = readKey(group: sharedGroup) {
            cachedKey = key
            return key
        }
        // Key from before #18c-2 (app-only keychain group): move it to the shared group,
        // keeping the same key so nothing needs to be re-published.
        if let legacy = readKey(group: nil) {
            // (The old copy stays: a delete without an access group would match both.)
            if storeKey(legacy) == errSecSuccess { NSLog("✅ [E2E] Key copied to the shared keychain group") }
            cachedKey = legacy
            return legacy
        }
        let key = Curve25519.KeyAgreement.PrivateKey()
        let status = storeKey(key)
        guard status == errSecSuccess else {
            NSLog("🚫 [E2E] Could not store key: \(status)")
            return nil
        }
        UserDefaults.standard.removeObject(forKey: "e2e_published_key_id")
        cachedKey = key
        return key
    }

    static func myPublicKey() -> Data? { myPrivateKey()?.publicKey.rawRepresentation }

    /// Publishes this phone's public key if the server may not have it.
    static func publishIfNeeded() { publish(force: false, then: nil) }

    /// Publishes the key now, even if this phone thinks the server already has it, then runs
    /// `then`. Used when a message arrives sealed for some other key of ours: the server holds
    /// a stale key (e.g. another phone logged in as us earlier, then we logged in here again),
    /// so every sender would keep using the wrong one.
    static func republishNow(then: @escaping () -> Void) { publish(force: true, then: then) }

    /// Forget that the key was published (new login): the next connect publishes it again.
    static func clearPublished() {
        let d = UserDefaults.standard
        for k in ["e2e_published_key_id", "e2e_published_uid", "e2e_published_at"] { d.removeObject(forKey: k) }
    }

    /// True if this envelope was sealed for a key that isn't this phone's key.
    static func sealedForOtherKey(_ body: [String: Any]) -> Bool {
        guard let env = body["e2e"] as? [String: Any], let rk = env["rk"] as? String, !rk.isEmpty,
              let pub = myPublicKey() else { return false }
        return rk != E2ECrypto.keyId(pub)
    }

    private static func publish(force: Bool, then: (() -> Void)?) {
        let uid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        guard !uid.isEmpty, !ApiAuth.token.isEmpty, let pub = myPublicKey() else { then?(); return }
        shared?.set(uid, forKey: "e2e_my_uid")
        let keyId = E2ECrypto.keyId(pub)
        let d = UserDefaults.standard
        if !force, d.string(forKey: "e2e_published_key_id") == keyId, d.string(forKey: "e2e_published_uid") == uid,
           Date().timeIntervalSince1970 - d.double(forKey: "e2e_published_at") < publishEvery { return }
        var request = URLRequest(url: URL(string: base + "set_e2e_key")!, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form(["uid": uid, "pub": pub.base64EncodedString()])
        request.addEnclosureSession()
        URLSession.shared.dataTask(with: request) { data, response, _ in
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            if json?["key_id"] as? String == keyId {
                d.set(keyId, forKey: "e2e_published_key_id")
                d.set(uid, forKey: "e2e_published_uid")
                d.set(Date().timeIntervalSince1970, forKey: "e2e_published_at")
                NSLog("✅ [E2E] Published key \(keyId)")
            } else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                NSLog("⚠️ [E2E] Publish failed: HTTP \(code) \(json?["message"] as? String ?? "")")
            }
            then?()
        }.resume()
    }

    struct LookupFailed: Error {}

    /// The public key of `uid`, or nil if they have none yet (old app). Throws when the
    /// server can't be reached. Blocking: call off the main thread.
    static func publicKey(of uid: String) throws -> Data? {
        guard !uid.isEmpty else { return nil }
        lock.lock()
        if let at = peerFetchedAt[uid], Date().timeIntervalSince(at) < peerTTL {
            defer { lock.unlock() }
            return peerKeys[uid]
        }
        lock.unlock()
        guard fetch([uid]) else { throw LookupFailed() }
        lock.lock(); defer { lock.unlock() }
        return peerKeys[uid]
    }

    /// Web phase 2: the linked browsers of `uid` (device id -> public key), refreshed like
    /// `publicKey(of:)`. Empty if they have none. Throws when the server can't be reached.
    static func devices(of uid: String) throws -> [String: Data] {
        _ = try publicKey(of: uid)
        lock.lock(); defer { lock.unlock() }
        return deviceKeys[uid] ?? [:]
    }

    /// The key of `uid` whose key id is `keyId`: their phone or one of their linked browsers (a
    /// message sent from Enclosure Web is sealed with the browser's key). Falls back to the phone
    /// key when the key id is unknown. Blocking.
    static func publicKey(of uid: String, keyId: String) throws -> Data? {
        let phone = try publicKey(of: uid)
        if keyId.isEmpty { return phone }
        if let p = phone, E2ECrypto.keyId(p) == keyId { return phone }
        for attempt in 0..<2 {
            lock.lock()
            let found = deviceKeys[uid]?.values.first { E2ECrypto.keyId($0) == keyId }
            lock.unlock()
            if let k = found { return k }
            if attempt == 0 && !fetch([uid]) { break }   // a browser linked just now: look again once
        }
        return phone
    }

    /// Cached public key of `uid` (even if due for a refresh), or nil. No network.
    static func cachedPublicKey(of uid: String) -> Data? {
        lock.lock()
        if let k = peerKeys[uid] { lock.unlock(); return k }
        lock.unlock()
        // After an app restart the memory cache is empty: use the key saved by the last fetch
        // (a group push sealed on the main thread went out without content until then).
        if let saved = shared?.string(forKey: "e2e_peer_" + uid).flatMap({ Data(base64Encoded: $0) }),
           saved.count == 32 {
            lock.lock(); if peerKeys[uid] == nil { peerKeys[uid] = saved }; lock.unlock()
            return saved
        }
        // Not known yet: fetch it in the background so the next push has it.
        lock.lock(); let fetchedBefore = peerFetchedAt[uid] != nil; lock.unlock()
        if Thread.isMainThread, !uid.isEmpty, !fetchedBefore {
            DispatchQueue.global(qos: .utility).async { fetch([uid]) }
        }
        return nil
    }

    /// Forget a cached key, e.g. after a message failed to open (they may have a new phone).
    static func forget(_ uid: String) {
        lock.lock(); peerFetchedAt.removeValue(forKey: uid); lock.unlock()
    }

    /// Fetches public keys of `uids` into the cache. Blocking: call off the main thread.
    @discardableResult
    static func fetch(_ uids: [String]) -> Bool {
        let wanted = uids.filter { !$0.isEmpty }
        guard !wanted.isEmpty else { return true }
        var request = URLRequest(url: URL(string: base + "get_e2e_keys")!, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form(["uids": wanted.joined(separator: ",")])
        request.addEnclosureSession()
        let done = DispatchSemaphore(value: 0)
        var found: [String: Data]?
        var foundDevices: [String: [String: Data]] = [:]
        URLSession.shared.dataTask(with: request) { data, _, _ in
            defer { done.signal() }
            guard let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  json["error_code"] as? String == "200" else { return }
            var keys: [String: Data] = [:]
            for row in json["data"] as? [[String: Any]] ?? [] {
                if let u = row["uid"] as? String, let p = (row["pub"] as? String).flatMap({ Data(base64Encoded: $0) }),
                   p.count == 32 { keys[u] = p }
                // web phase 2: linked browsers
                guard let u = row["uid"] as? String else { continue }
                var dm: [String: Data] = [:]
                for d in row["devices"] as? [[String: Any]] ?? [] {
                    if let id = d["device"] as? String, id.range(of: "^w[0-9]{1,10}$", options: .regularExpression) != nil,
                       let p = (d["pub"] as? String).flatMap({ Data(base64Encoded: $0) }), p.count == 32 { dm[id] = p }
                }
                foundDevices[u] = dm
            }
            found = keys
        }.resume()
        done.wait()
        guard let keys = found else { return false }
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        for u in wanted {
            if let new = keys[u] { KeyChangeNotice.seen(u, keyId: E2ECrypto.keyId(new)) }
            peerKeys[u] = keys[u]
            if let dm = foundDevices[u], !dm.isEmpty { deviceKeys[u] = dm } else { deviceKeys.removeValue(forKey: u) }
            peerFetchedAt[u] = now
            if let k = keys[u] { shared?.set(k.base64EncodedString(), forKey: "e2e_peer_" + u) }
            // Web phase 3: their linked browsers too (key id -> key), so the notification
            // extension can open a push sent from Enclosure Web.
            let dev = (foundDevices[u] ?? [:]).values.reduce(into: [String: String]()) { $0[E2ECrypto.keyId($1)] = $1.base64EncodedString() }
            if dev.isEmpty { shared?.removeObject(forKey: "e2e_peerdev_" + u) } else { shared?.set(dev, forKey: "e2e_peerdev_" + u) }
        }
        return true
    }

    private static func form(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return Data(fields.map { k, v in
            "\(k)=\(v.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }.joined(separator: "&").utf8)
    }
}
