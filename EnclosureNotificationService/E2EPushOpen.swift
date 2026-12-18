import CryptoKit
import Foundation
import Security

/// Opens end-to-end encrypted chat pushes in the Notification Service Extension (#18c-2).
///
/// The app (Enclosure/Utility/E2EKeys, E2EPush, E2ECrypto) keeps this phone's private key
/// in the keychain group shared with this extension, and writes the public keys of the
/// people it talks to into the shared app group defaults ("e2e_peer_<uid>"). The crypto
/// below is the open half of E2ECrypto v1 and must stay byte-identical to it.
enum E2EPushOpen {
    private static let group = "group.com.enclosure.data"
    private static let info = Data("enclosure-e2e-v1".utf8)

    /// Request field -> data key, as in E2EPush.fields.
    private static let fields: [(String, String)] = [
        ("body", "body"), ("message", "messagePower"), ("document", "documentPower"),
        ("extension", "extensionPower"), ("name", "namepower"), ("phone", "phonePower"),
        ("miceTiming", "miceTimingPower"), ("micPhoto", "micPhotoPower"),
        ("replytextData", "replytextDataPower"), ("replyOldData", "replyOldDataPower"),
        ("caption", "captionPower"), ("thumbnail", "thumbnailPower"), ("fileName", "fileNamePower"),
        ("fileNameThumbnail", "fileNameThumbnailPower"), ("docSize", "docSizePower"),
    ]

    /// The push's data with its "e2e" content opened into the usual keys (msgKey included),
    /// or nil when there is nothing to open or it can't be opened (the generic text stays).
    static func open(_ userInfo: [AnyHashable: Any]) -> [AnyHashable: Any]? {
        guard let e2e = userInfo["e2e"] as? String, !e2e.isEmpty,
              let envelope = (try? JSONSerialization.jsonObject(with: Data(e2e.utf8))) as? [String: Any] else { return nil }
        let shared = UserDefaults(suiteName: group)
        let from = envelope["f"] as? String ?? userInfo["friendUidKey"] as? String ?? ""
        let modelId = userInfo["modelIdPower"] as? String ?? ""
        guard let me = shared?.string(forKey: "e2e_my_uid"), !me.isEmpty, !from.isEmpty, !modelId.isEmpty,
              let senderPub = senderKey(shared, from: from, keyId: envelope["sk"] as? String ?? ""),
              let mine = myPrivateKey() else {
            NSLog("ℹ️ [E2E-NSE] No key to open push \(modelId) from \(from)")
            return nil
        }
        let aad = Data("enclosure-e2e-v1|\(from)|\(me)|push:\(modelId)".utf8)
        guard let plain = try? openEnvelope(envelope, aad: aad, receiver: mine, senderPublic: senderPub),
              let inner = (try? JSONSerialization.jsonObject(with: plain)) as? [String: Any] else {
            NSLog("⚠️ [E2E-NSE] Could not open push \(modelId) from \(from)")
            return nil
        }
        var out = userInfo
        out["e2e"] = nil
        for (field, key) in fields { if let v = inner[field] as? String { out[key] = v } }
        let body = inner["body"] as? String ?? ""
        let count = Int(userInfo["selectionCount"] as? String ?? "1") ?? 1
        out["msgKey"] = count > 1 ? "\(body)&\(count)" : body
        return out
    }

    private static func myPrivateKey() -> Curve25519.KeyAgreement.PrivateKey? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: "com.enclosure.e2e",
                                kSecAttrAccount as String: "identity-x25519",
                                kSecAttrAccessGroup as String: group,
                                kSecReturnData as String: true]
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        guard status == errSecSuccess, let data = out as? Data else {
            NSLog("⚠️ [E2E-NSE] Keychain read failed: \(status)")
            return nil
        }
        return try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: data)
    }

    /// The sender's phone key, or (a push sent from Enclosure Web) the key of their linked browser
    /// named by the envelope's key id, as the app saved them ("e2e_peerdev_<uid>").
    private static func senderKey(_ shared: UserDefaults?, from: String, keyId sk: String) -> Data? {
        let phone = shared?.string(forKey: "e2e_peer_" + from).flatMap { Data(base64Encoded: $0) }
        if sk.isEmpty { return phone }
        if let p = phone, keyId(p) == sk { return p }
        if let b64 = (shared?.dictionary(forKey: "e2e_peerdev_" + from) as? [String: String])?[sk],
           let k = Data(base64Encoded: b64), k.count == 32 { return k }
        return phone
    }

    private static func keyId(_ pub: Data) -> String {
        SHA256.hash(data: pub).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private static func openEnvelope(_ envelope: [String: Any], aad: Data,
                                     receiver: Curve25519.KeyAgreement.PrivateKey, senderPublic: Data) throws -> Data {
        struct Bad: Error {}
        guard (envelope["v"] as? Int) == 1,
              let e = (envelope["e"] as? String).flatMap({ Data(base64Encoded: $0) }), e.count == 32,
              let n = (envelope["n"] as? String).flatMap({ Data(base64Encoded: $0) }), n.count == 12,
              let c = (envelope["c"] as? String).flatMap({ Data(base64Encoded: $0) }), c.count >= 16,
              let ephemeral = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: e),
              let sender = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: senderPublic) else { throw Bad() }
        let rPub = receiver.publicKey.rawRepresentation
        if let rk = envelope["rk"] as? String, rk != keyId(rPub) { throw Bad() }
        let dh1 = try receiver.sharedSecretFromKeyAgreement(with: ephemeral)
        let dh2 = try receiver.sharedSecretFromKeyAgreement(with: sender)
        let ikm = dh1.withUnsafeBytes { Data($0) } + dh2.withUnsafeBytes { Data($0) }
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), salt: e + senderPublic + rPub,
                                         info: info, outputByteCount: 32)
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: n), ciphertext: c.dropLast(16), tag: c.suffix(16))
        return try AES.GCM.open(box, using: key, authenticating: aad)
    }
}
