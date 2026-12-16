import Foundation

/// Encrypts inbox frames end to end (#18b). Same rules as Android Utils/E2EFrames.java.
///
/// The body of "msg", "reaction", "edit" and "delete" frames becomes {"e2e": envelope};
/// the server still sees who talks to whom, the message id and the kind, but not the
/// content. Groups are covered too: each member gets their own 1:1 copy.
///
/// Until every phone runs this version, a receiver without a published key gets the plain
/// body, and plain bodies from old apps are still accepted.
enum E2EFrames {
    struct NotNow: Error {}

    static func isSealed(_ kind: String) -> Bool {
        kind == "msg" || kind == "reaction" || kind == "edit" || kind == "delete"
    }

    /// The frame with its body encrypted for the receiver. Throws `NotNow` when the
    /// receiver's key can't be looked up right now (the caller keeps the frame and tries
    /// again later, so nothing goes out unencrypted because of a network blip).
    static func seal(myUid: String, frame: String) throws -> String {
        guard var f = LocalMessageStore.dict(frame) else { return frame }
        let kind = f["kind"] as? String ?? ""
        guard isSealed(kind), let body = f["body"] as? [String: Any], body["e2e"] == nil else { return frame }
        let to = f["to"] as? String ?? ""
        let theirs: Data?
        do { theirs = try E2EKeys.publicKey(of: to) } catch { throw NotNow() }
        guard let theirs = theirs, let mine = E2EKeys.myPrivateKey() else { return frame }   // old app: plain
        let aad = E2ECrypto.aad(from: myUid, to: to, id: f["id"] as? String ?? "")
        guard let plain = LocalMessageStore.json(body).map({ Data($0.utf8) }),
              let env = try? E2ECrypto.seal(plain, aad: aad, sender: mine, receiverPublic: theirs) else {
            NSLog("🚫 [E2E] Could not encrypt; sending nothing")
            throw NotNow()
        }
        f["body"] = ["e2e": env]
        // Web phase 2: a copy for each of their linked browsers ("devs") and for each of mine
        // ("self", so Enclosure Web shows what this phone sent). Same plaintext and additional
        // data; each copy is sealed for that browser's own key.
        let theirDevices: [String: Data], myDevices: [String: Data]
        do {
            theirDevices = try E2EKeys.devices(of: to)
            myDevices = to == myUid ? [:] : try E2EKeys.devices(of: myUid)
        } catch { throw NotNow() }
        var devs: [String: Any] = [:], selfCopies: [String: Any] = [:]
        for (d, k) in theirDevices {
            guard let e = try? E2ECrypto.seal(plain, aad: aad, sender: mine, receiverPublic: k) else { throw NotNow() }
            devs[d] = e
        }
        for (d, k) in myDevices {
            guard let e = try? E2ECrypto.seal(plain, aad: aad, sender: mine, receiverPublic: k) else { throw NotNow() }
            selfCopies[d] = e
        }
        if !devs.isEmpty { f["devs"] = devs }
        if !selfCopies.isEmpty { f["self"] = selfCopies }
        guard let out = LocalMessageStore.json(f) else { throw NotNow() }
        return out
    }

    enum Opened {
        case body([String: Any])
        case notNow        // sender's key unknown right now: don't ack, it comes again
        case undecryptable // ack and drop
    }

    /// `to` is the chat the message belongs to: `myUid` for messages sent to me, or the other
    /// person for a copy of my own message sent from Enclosure Web (web phase 2). The sender key
    /// is picked by the envelope's key id ("sk"): their phone or one of their browsers.
    static func open(myUid: String, from: String, to: String? = nil, id: String, body: [String: Any]) -> Opened {
        guard let env = body["e2e"] else { return .body(body) }
        guard let envelope = env as? [String: Any], let mine = E2EKeys.myPrivateKey() else { return .undecryptable }
        let aad = E2ECrypto.aad(from: from, to: to ?? myUid, id: id)
        let sk = envelope["sk"] as? String ?? ""
        for _ in 0..<2 {
            let theirs: Data?
            do { theirs = try E2EKeys.publicKey(of: from, keyId: sk) } catch { return .notNow }
            if let theirs = theirs {
                do {
                    let plain = try E2ECrypto.open(envelope, aad: aad, receiver: mine, senderPublic: theirs)
                    if let d = try JSONSerialization.jsonObject(with: plain) as? [String: Any] { return .body(d) }
                } catch {
                    NSLog("⚠️ [E2E] Could not decrypt \(id) from \(from): \(error)")
                }
            }
            E2EKeys.forget(from)   // they may have a new phone: fetch their key again
        }
        return .undecryptable
    }
}
