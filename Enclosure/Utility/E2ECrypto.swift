import CryptoKit
import Foundation

/// End-to-end encryption, version 1 (#18). Same bytes as Android Utils/E2ECrypto.java.
///
/// Every phone has an X25519 key pair; the server only keeps the public key. To seal a
/// message for R, the sender S makes a one-time key pair E and derives
///
///     key = HKDF-SHA256(ikm: DH(E, R) || DH(S, R), salt: E.pub || S.pub || R.pub,
///                       info: "enclosure-e2e-v1", 32 bytes)
///
/// and encrypts with AES-256-GCM (12-byte random nonce, 16-byte tag). DH(E, R) keeps the
/// key unique per message; DH(S, R) proves the message came from S. The additional data
/// binds the ciphertext to sender, receiver and message id, so the server cannot move it
/// to another chat or message.
///
/// Envelope (JSON): {"v":1,"sk":<sender key id>,"rk":<receiver key id>,"e":<E.pub>,"n":<nonce>,"c":<ciphertext+tag>}
/// (binary fields base64). Key id = first 16 hex chars of SHA-256(public key).
enum E2ECrypto {
    static let version = 1
    private static let info = Data("enclosure-e2e-v1".utf8)

    enum Failure: Error { case badEnvelope, wrongKey, badKey }

    static func keyId(_ publicKey: Data) -> String {
        SHA256.hash(data: publicKey).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func aad(from: String, to: String, id: String) -> Data {
        Data("enclosure-e2e-v1|\(from)|\(to)|\(id)".utf8)
    }

    static func seal(_ plaintext: Data, aad: Data,
                     sender: Curve25519.KeyAgreement.PrivateKey, receiverPublic: Data) throws -> [String: Any] {
        try seal(plaintext, aad: aad, sender: sender, receiverPublic: receiverPublic,
                 ephemeral: Curve25519.KeyAgreement.PrivateKey(), nonce: AES.GCM.Nonce())
    }

    /// Fixed ephemeral key and nonce: only for test vectors.
    static func seal(_ plaintext: Data, aad: Data, sender: Curve25519.KeyAgreement.PrivateKey,
                     receiverPublic: Data, ephemeral: Curve25519.KeyAgreement.PrivateKey,
                     nonce: AES.GCM.Nonce) throws -> [String: Any] {
        guard let receiver = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: receiverPublic) else {
            throw Failure.badKey
        }
        let ePub = ephemeral.publicKey.rawRepresentation
        let sPub = sender.publicKey.rawRepresentation
        let key = try derive(dh1: ephemeral.sharedSecretFromKeyAgreement(with: receiver),
                             dh2: sender.sharedSecretFromKeyAgreement(with: receiver),
                             salt: ePub + sPub + receiverPublic)
        let box = try AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: aad)
        return ["v": version, "sk": keyId(sPub), "rk": keyId(receiverPublic),
                "e": ePub.base64EncodedString(),
                "n": Data(box.nonce).base64EncodedString(),
                "c": (box.ciphertext + box.tag).base64EncodedString()]
    }

    static func open(_ envelope: [String: Any], aad: Data,
                     receiver: Curve25519.KeyAgreement.PrivateKey, senderPublic: Data) throws -> Data {
        guard (envelope["v"] as? Int) == version,
              let e = (envelope["e"] as? String).flatMap({ Data(base64Encoded: $0) }), e.count == 32,
              let n = (envelope["n"] as? String).flatMap({ Data(base64Encoded: $0) }), n.count == 12,
              let c = (envelope["c"] as? String).flatMap({ Data(base64Encoded: $0) }), c.count >= 16,
              let ephemeral = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: e),
              let sender = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: senderPublic) else {
            throw Failure.badEnvelope
        }
        let rPub = receiver.publicKey.rawRepresentation
        if let rk = envelope["rk"] as? String, rk != keyId(rPub) { throw Failure.wrongKey }
        let key = try derive(dh1: receiver.sharedSecretFromKeyAgreement(with: ephemeral),
                             dh2: receiver.sharedSecretFromKeyAgreement(with: sender),
                             salt: e + senderPublic + rPub)
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: n),
                                        ciphertext: c.dropLast(16), tag: c.suffix(16))
        return try AES.GCM.open(box, using: key, authenticating: aad)
    }

    private static func derive(dh1: SharedSecret, dh2: SharedSecret, salt: Data) -> SymmetricKey {
        let ikm = dh1.withUnsafeBytes { Data($0) } + dh2.withUnsafeBytes { Data($0) }
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), salt: salt,
                                      info: info, outputByteCount: 32)
    }
}
