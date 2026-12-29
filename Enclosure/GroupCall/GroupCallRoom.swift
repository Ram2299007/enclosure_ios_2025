import Foundation
import UIKit
import CryptoKit
import LiveKit

/// One group call through our LiveKit SFU (roadmap #19). Same protocol as Android
/// groupcall/GroupCallRoom.kt:
///
/// - Join: turn-cred `GET /api/group-call/token?call=<call room id>` (we must already be in that
///   call-signal room) gives the SFU url, a token, our identity (= app uid) and our TURN servers.
/// - #19d end-to-end encryption: every member encrypts its frames with its own random media key
///   (LiveKit frame encryption, per-participant keys, default salt/magic bytes, PBKDF2, GCM).
///   The key goes to each other member on data topic "enclosure-e2ee-key" as
///   `{"v":1,"t":"key","env":<E2ECrypto envelope, AAD "callkey:<sfu room>">}`; `{"v":1,"t":"want"}`
///   asks a member to send theirs again. When someone leaves we switch to a new key.
///   Media only (deprecated E2EEOptions), like Android: the data channel isn't LiveKit-encrypted.
///
/// Callbacks arrive on the main queue.
final class GroupCallRoom: NSObject, RoomDelegate, @unchecked Sendable {
    struct Join {
        let url: String
        let token: String
        let identity: String
        let room: String
        let iceServers: [IceServer]
    }

    var onConnected: (() -> Void)?
    var onJoined: ((String) -> Void)?
    var onLeft: ((String) -> Void)?
    var onVideo: ((String, VideoTrack?) -> Void)?      // nil = gone
    var onVideoMuted: ((String, Bool) -> Void)?
    var onEncryption: ((String, Bool) -> Void)?
    var onDisconnected: (() -> Void)?

    static let tokenURL = "https://turn.enclosuremessenger.com/api/group-call/token"
    private static let keyTopic = "enclosure-e2ee-key"

    private let keyProvider = BaseKeyProvider(isSharedKey: false)
    private(set) lazy var room = Room(delegate: self, roomOptions: RoomOptions(e2eeOptions: E2EEOptions(keyProvider: keyProvider)))
    private var myIdentity = ""
    private var sfuRoom = ""
    private var myMediaKey = GroupCallRoom.newMediaKey()
    private var lastAsked: [String: Date] = [:]
    /// Enclosure Web: which key a member uses (key id), when it isn't their phone's. A browser joins with
    /// its own key: it says so in "want" (kid) and its key messages carry it (sk). Under `lock`.
    private var keyIdOf: [String: String] = [:]
    private let lock = NSLock()

    // MARK: join

    /// Blocking network call: off the main queue. 403 right after joining the call room can
    /// mean our join has not landed yet; the caller retries.
    static func fetchJoin(callRoomId: String) throws -> Join {
        let session = ApiAuth.token
        guard !session.isEmpty else { throw URLError(.userAuthenticationRequired) }
        var comps = URLComponents(string: tokenURL)!
        comps.queryItems = [URLQueryItem(name: "call", value: callRoomId)]
        var req = URLRequest(url: comps.url!, timeoutInterval: 15)
        req.setValue(session, forHTTPHeaderField: ApiAuth.header)
        let sem = DispatchSemaphore(value: 0)
        var out: Result<Join, Error> = .failure(URLError(.unknown))
        URLSession.shared.dataTask(with: req) { data, resp, err in
            defer { sem.signal() }
            if let err = err { out = .failure(err); return }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200, let data = data,
                  let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let url = j["url"] as? String, let token = j["token"] as? String else {
                out = .failure(URLError(.badServerResponse, userInfo: ["status": code])); return
            }
            let ice = (j["iceServers"] as? [[String: Any]] ?? []).map {
                IceServer(urls: $0["urls"] as? [String] ?? [], username: $0["username"] as? String,
                          credential: $0["credential"] as? String)
            }
            out = .success(Join(url: url, token: token, identity: j["identity"] as? String ?? "",
                                room: j["room"] as? String ?? "", iceServers: ice))
        }.resume()
        sem.wait()
        return try out.get()
    }

    /// Connect, then microphone on (and camera when `camera`).
    func connect(_ join: Join, camera: Bool) {
        myIdentity = join.identity
        sfuRoom = join.room
        keyProvider.setKey(key: myMediaKey, participantId: myIdentity, index: 0)
        // Video calls on the loudspeaker, voice calls on the earpiece.
        AudioManager.shared.audioSession.isSpeakerOutputPreferred = camera
        Task {
            do {
                // Our TURN only as a fallback: ICE ranks relay candidates last.
                try await room.connect(url: join.url, token: join.token,
                                       connectOptions: ConnectOptions(iceServers: join.iceServers))
            } catch {
                NSLog("⚠️ [GroupCall] connect failed: \(error)")
                main { self.onDisconnected?() }
                return
            }
            // A mic or camera that won't start doesn't end the call: we still hear and see the others.
            do { try await room.localParticipant.setMicrophone(enabled: true) }
            catch { NSLog("⚠️ [GroupCall] microphone: \(error)") }
            if camera {
                do { try await room.localParticipant.setCamera(enabled: true) }
                catch { NSLog("⚠️ [GroupCall] camera: \(error)") }
                attachTurn()
                if let t = room.localParticipant.firstCameraVideoTrack { main { self.onVideo?(self.myIdentity, t) } }
            }
        }
    }

    func setMicrophone(_ on: Bool) { Task { try? await room.localParticipant.setMicrophone(enabled: on) } }

    func setCamera(_ on: Bool) {
        Task {
            try? await room.localParticipant.setCamera(enabled: on)
            if on { attachTurn() }
            let t = on ? room.localParticipant.firstCameraVideoTrack : nil
            main { self.onVideo?(self.myIdentity, t) }
        }
    }

    /// Kept here: a capturer holds its processor weakly.
    private let turn = CameraTurnProcessor()

    private func attachTurn() {
        guard let cam = (room.localParticipant.firstCameraVideoTrack as? LocalVideoTrack)?.capturer as? CameraCapturer,
              cam.processor !== turn else { return }
        turn.capturer = cam
        cam.processor = turn
    }

    func switchCamera() {
        Task {
            if let t = room.localParticipant.firstCameraVideoTrack as? LocalVideoTrack,
               let cam = t.capturer as? CameraCapturer {
                _ = try? await cam.switchCameraPosition()
            }
        }
    }

    func setSpeaker(_ on: Bool) { AudioManager.shared.audioSession.isSpeakerOutputPreferred = on }

    func leave() { Task { await room.disconnect() } }

    var remoteCount: Int { room.remoteParticipants.count }

    // MARK: RoomDelegate (any queue)

    func room(_ room: Room, didUpdateConnectionState connectionState: ConnectionState, from old: ConnectionState) {
        if connectionState == .connected, old != .connected, old != .reconnecting {
            let ids = room.remoteParticipants.keys.map(\.stringValue)
            main {
                self.onConnected?()
                ids.forEach { self.onJoined?($0) }   // people already there get no "connect" event
            }
            sendMyKey(to: ids)
        }
    }

    func room(_ room: Room, didDisconnectWithError error: LiveKitError?) { main { self.onDisconnected?() } }

    func room(_ room: Room, participantDidConnect participant: RemoteParticipant) {
        guard let id = participant.identity?.stringValue else { return }
        main { self.onJoined?(id) }
        sendMyKey(to: [id])
    }

    func room(_ room: Room, participantDidDisconnect participant: RemoteParticipant) {
        guard let id = participant.identity?.stringValue else { return }
        lock.lock(); keyIdOf[id] = nil; lock.unlock()
        main { self.onLeft?(id) }
        rotateMyKey()
    }

    func room(_ room: Room, participant: RemoteParticipant, didSubscribeTrack publication: RemoteTrackPublication) {
        guard let id = participant.identity?.stringValue, let t = publication.track as? VideoTrack else { return }
        main { self.onVideo?(id, t) }
    }

    func room(_ room: Room, participant: RemoteParticipant, didUnsubscribeTrack publication: RemoteTrackPublication) {
        guard let id = participant.identity?.stringValue, publication.kind == .video else { return }
        main { self.onVideo?(id, nil) }
    }

    func room(_ room: Room, participant: Participant, trackPublication: TrackPublication, didUpdateIsMuted isMuted: Bool) {
        guard let id = participant.identity?.stringValue, trackPublication.kind == .video,
              participant is RemoteParticipant else { return }
        main { self.onVideoMuted?(id, isMuted) }
    }

    func room(_ room: Room, participant: RemoteParticipant?, didReceiveData data: Data, forTopic topic: String, encryptionType: EncryptionType) {
        guard topic == Self.keyTopic, let from = participant?.identity?.stringValue else { return }
        onKeyMessage(from: from, data: data)
    }

    func room(_ room: Room, trackPublication: TrackPublication, didUpdateE2EEState state: E2EEState) {
        guard let p = room.remoteParticipants.values.first(where: { $0.trackPublications[trackPublication.sid] != nil }),
              let id = p.identity?.stringValue else { return }
        NSLog("🔐 [GroupCall] E2EE \(id) \(trackPublication.kind == .video ? "video" : "audio"): \(state)")
        switch state {
        case .ok: main { self.onEncryption?(id, true) }
        case .missing_key, .decryption_failed:
            main { self.onEncryption?(id, false) }
            askForKey(from: id)
        default: break
        }
    }

    // MARK: #19d media keys

    private func sendMyKey(to identities: [String]) {
        lock.lock(); let key = myMediaKey; let me = myIdentity; let sfu = sfuRoom; lock.unlock()
        for to in identities where !to.isEmpty && to != me {
            lock.lock(); let kid = keyIdOf[to] ?? ""; lock.unlock()
            DispatchQueue.global(qos: .userInitiated).async {
                guard let mine = E2EKeys.myPrivateKey(),
                      let theirs = (try? E2EKeys.publicKey(of: to, keyId: kid)) ?? nil,
                      let env = try? E2ECrypto.seal(Data(key.utf8), aad: Self.keyAad(from: me, to: to, sfu: sfu),
                                                    sender: mine, receiverPublic: theirs),
                      let body = LocalMessageStore.json(["v": 1, "t": "key", "env": env]) else {
                    NSLog("⚠️ [GroupCall] can't seal media key for \(to)")
                    return
                }
                self.publish(Data(body.utf8), to: to)
            }
        }
    }

    private func publish(_ data: Data, to: String) {
        Task {
            try? await room.localParticipant.publish(data: data, options: DataPublishOptions(
                destinationIdentities: [Participant.Identity(from: to)], topic: Self.keyTopic, reliable: true))
        }
    }

    private func onKeyMessage(from: String, data: Data) {
        guard let msg = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        switch msg["t"] as? String {
        case "want":
            if let kid = msg["kid"] as? String, Self.isKeyId(kid) { lock.lock(); keyIdOf[from] = kid; lock.unlock() }
            sendMyKey(to: [from])
        case "key":
            guard let env = msg["env"] as? [String: Any] else { return }
            lock.lock(); let me = myIdentity; let sfu = sfuRoom; lock.unlock()
            DispatchQueue.global(qos: .userInitiated).async {
                guard let mine = E2EKeys.myPrivateKey() else { return }
                let aad = Self.keyAad(from: from, to: me, sfu: sfu)
                // their phone, or the browser they joined from (Enclosure Web): the sender key id says which
                let sk = (env["sk"] as? String).flatMap { Self.isKeyId($0) ? $0 : nil } ?? ""
                func open() -> Data? {
                    guard let theirs = (try? E2EKeys.publicKey(of: from, keyId: sk)) ?? nil else { return nil }
                    return try? E2ECrypto.open(env, aad: aad, receiver: mine, senderPublic: theirs)
                }
                var key = open()
                if key == nil { E2EKeys.forget(from); key = open() }   // they may have a new phone
                guard let key = key, let s = String(data: key, encoding: .utf8) else {
                    NSLog("⚠️ [GroupCall] bad media key from \(from)")
                    return
                }
                if !sk.isEmpty { self.lock.lock(); self.keyIdOf[from] = sk; self.lock.unlock() }   // seal ours for that key too
                self.keyProvider.setKey(key: s, participantId: from, index: 0)
                NSLog("🔐 [GroupCall] media key from \(from) set")
            }
        default:
            break
        }
    }

    private func askForKey(from: String) {
        lock.lock()
        let now = Date()
        if let at = lastAsked[from], now.timeIntervalSince(at) < 3 { lock.unlock(); return }
        lastAsked[from] = now
        lock.unlock()
        publish(Data(#"{"v":1,"t":"want"}"#.utf8), to: from)
    }

    private func rotateMyKey() {
        lock.lock()
        guard !myIdentity.isEmpty else { lock.unlock(); return }
        myMediaKey = Self.newMediaKey()
        let key = myMediaKey, me = myIdentity
        lock.unlock()
        keyProvider.setKey(key: key, participantId: me, index: 0)
        sendMyKey(to: room.remoteParticipants.keys.map(\.stringValue))
    }

    private static func isKeyId(_ s: String) -> Bool { s.range(of: "^[0-9a-f]{16}$", options: .regularExpression) != nil }

    private static func keyAad(from: String, to: String, sfu: String) -> Data {
        E2ECrypto.aad(from: from, to: to, id: "callkey:" + sfu)
    }

    private static func newMediaKey() -> String {
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        return key.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private func main(_ f: @escaping () -> Void) { DispatchQueue.main.async(execute: f) }
}


/// The app is portrait-locked and LiveKit's camera takes its turn from the screen, so a phone held
/// sideways sent a sideways picture. This sets each camera frame's rotation from how the phone is
/// actually held (UIDevice), with the same values WebRTC's camera capturer uses for each screen
/// orientation: like WhatsApp, and like our 1:1 video calls.
final class CameraTurnProcessor: NSObject, VideoProcessor, @unchecked Sendable {
    weak var capturer: CameraCapturer?
    private let lock = NSLock()
    private var held: UIDeviceOrientation = .portrait
    private var observer: NSObjectProtocol?

    override init() {
        super.init()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            self.update(UIDevice.current.orientation)
            self.observer = NotificationCenter.default.addObserver(
                forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.update(UIDevice.current.orientation)
            }
        }
    }

    deinit {
        if let o = observer {
            NotificationCenter.default.removeObserver(o)
            DispatchQueue.main.async { UIDevice.current.endGeneratingDeviceOrientationNotifications() }
        }
    }

    private func update(_ o: UIDeviceOrientation) {
        guard o.isPortrait || o.isLandscape else { return }   // flat on a table: keep the last one
        lock.lock(); held = o; lock.unlock()
    }

    func process(frame: VideoFrame) -> VideoFrame? {
        // 90 = the portrait screen's value: anything else means the screen itself turned.
        guard frame.rotation == ._90 else { return frame }
        lock.lock(); let o = held; lock.unlock()
        let front = capturer?.position != .back
        let want: VideoRotation
        switch o {
        case .portraitUpsideDown: want = ._270
        case .landscapeLeft: want = front ? ._180 : ._0    // = screen landscapeRight
        case .landscapeRight: want = front ? ._0 : ._180   // = screen landscapeLeft
        default: return frame
        }
        return VideoFrame(dimensions: frame.dimensions, rotation: want, timeStampNs: frame.timeStampNs, buffer: frame.buffer)
    }
}
