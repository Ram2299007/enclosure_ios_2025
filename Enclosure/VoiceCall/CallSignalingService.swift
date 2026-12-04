#if !targetEnvironment(simulator)
import Foundation
import WebRTC

// MARK: - Signaling Message Types
enum SignalingMessageType: String {
    case offer      = "offer"
    case answer     = "answer"
    case candidate  = "candidate"
    case candidates = "candidates"
    case endCall    = "endCall"
    case cameraState = "cameraState"
}

// MARK: - Delegate
protocol CallSignalingDelegate: AnyObject {
    /// Remote peer sent us an SDP offer
    func signalingService(_ service: CallSignalingService, didReceiveOffer sdp: String, fromPeer peerId: String)
    /// Remote peer sent us an SDP answer
    func signalingService(_ service: CallSignalingService, didReceiveAnswer sdp: String, fromPeer peerId: String)
    /// Remote peer sent an ICE candidate
    func signalingService(_ service: CallSignalingService, didReceiveICECandidate candidate: [String: Any], fromPeer peerId: String)
    /// Remote peer joined the room (new peer ID appeared)
    func signalingService(_ service: CallSignalingService, peerJoined peerId: String, name: String, photo: String)
    /// Room is empty (the room was closed) — other side ended the call
    func signalingServicePeerCountDroppedToZero(_ service: CallSignalingService)
    /// Remote peer sent endCall signal
    func signalingServiceReceivedEndCall(_ service: CallSignalingService, fromPeer peerId: String)
    /// Remote peer changed camera state
    func signalingService(_ service: CallSignalingService, remoteCameraStateChanged cameraOff: Bool, fromPeer peerId: String)
    /// #19: every peer-list update, before the 1:1 handling. Return true to consume it (the 1:1
    /// sessions do when a third person is in the room and they move to the group call).
    func signalingService(_ service: CallSignalingService, peerList others: [GroupCallPresence.Peer]) -> Bool
}

extension CallSignalingDelegate {
    func signalingService(_ service: CallSignalingService, peerList others: [GroupCallPresence.Peer]) -> Bool { false }
}

// MARK: - CallSignalingService
/// Call signaling over our WebSocket server (wss://turn.enclosuremessenger.com/ws/call,
/// pm2 "call-signal" on the call server). Replaces the Firebase RTDB rooms/{roomId} node;
/// same messages as before and as Android (CallSignaling.java).
///
/// The server keeps the room's peer list and forwards messages. If the socket drops, this
/// class reconnects and joins again; the server keeps our place in the room for 30 s and
/// holds messages for us meanwhile. All state is used on the main queue and delegate
/// callbacks arrive on the main queue.
final class CallSignalingService {

    weak var delegate: CallSignalingDelegate?

    private static let url = URL(string: "wss://turn.enclosuremessenger.com/ws/call")!
    private static let maxOutbox = 500

    private let roomId: String
    private let myPeerId: String
    private let myName: String
    private let myPhoto: String

    private let session = URLSession(configuration: .default)
    private var task: URLSessionWebSocketTask?
    private var isOpen = false
    private var stopped = true
    private var attempt = 0
    private var outbox: [String] = []
    private var reconnectWork: DispatchWorkItem?
    private var pingTimer: Timer?

    private var knownPeers: Set<String> = []

    // ICE candidate batching — collect for 150 ms, then send one message
    private var pendingCandidates: [String: [RTCIceCandidate]] = [:]
    private var candidateBatchTimers: [String: DispatchWorkItem] = [:]

    // MARK: - Init
    init(roomId: String, myPeerId: String, myName: String, myPhoto: String) {
        self.roomId = roomId
        self.myPeerId = myPeerId
        self.myName = myName
        self.myPhoto = myPhoto
    }

    // MARK: - Start / Stop

    func start() {
        onMain {
            self.stopped = false
            self.connect()
            NSLog("✅ [Signaling] Started for room: \(self.roomId), myPeerId: \(self.myPeerId)")
        }
    }

    /// removeRoom: true ends the call for everyone in the room.
    func stop(removeRoom: Bool) {
        onMain {
            guard !self.stopped else { return }
            self.stopped = true
            self.reconnectWork?.cancel()
            self.pingTimer?.invalidate()
            self.pingTimer = nil
            self.candidateBatchTimers.values.forEach { $0.cancel() }
            self.candidateBatchTimers.removeAll()
            self.pendingCandidates.removeAll()

            if let task = self.task {
                if self.isOpen, let leave = Self.json(["t": "leave", "removeRoom": removeRoom]) {
                    // Frames are sent in order, so a queued endCall goes out before this.
                    task.send(.string(leave)) { _ in
                        task.cancel(with: .normalClosure, reason: nil)
                    }
                } else {
                    task.cancel(with: .normalClosure, reason: nil)
                }
            }
            self.task = nil
            self.isOpen = false
            self.outbox.removeAll()
            NSLog("🔴 [Signaling] Stopped for room: \(self.roomId) (removeRoom=\(removeRoom))")
        }
    }

    /// #19 handoff: drop the socket without leaving the room. The server keeps our place for
    /// its grace period; the group screen joins again with the same peerId and takes it over.
    func detach() {
        onMain {
            guard !self.stopped else { return }
            self.stopped = true
            self.reconnectWork?.cancel()
            self.pingTimer?.invalidate()
            self.pingTimer = nil
            self.candidateBatchTimers.values.forEach { $0.cancel() }
            self.candidateBatchTimers.removeAll()
            self.pendingCandidates.removeAll()
            self.task?.cancel(with: .goingAway, reason: nil)
            self.task = nil
            self.isOpen = false
            self.outbox.removeAll()
            NSLog("➡️ [Signaling] Detached from room: \(self.roomId)")
        }
    }

    // MARK: - Connection

    private func connect() {
        guard !stopped, task == nil else { return }
        Self.idToken { [weak self] token in
            self?.onMain {
                guard let self = self, !self.stopped, self.task == nil else { return }
                guard let token = token else { self.scheduleReconnect(); return }
                var request = URLRequest(url: Self.url)
                request.setValue(token, forHTTPHeaderField: ApiAuth.header)
                let task = self.session.webSocketTask(with: request)
                self.task = task
                task.resume()
                // URLSessionWebSocketTask has no "opened" callback; the first frame is the join.
                task.send(.string(self.joinMessage())) { error in
                    self.onMain {
                        guard task === self.task, !self.stopped else { return }
                        if let error = error { self.lost(task, why: error.localizedDescription); return }
                        self.isOpen = true
                        self.attempt = 0
                        let queued = self.outbox
                        self.outbox.removeAll()
                        queued.forEach { self.sendRaw($0) }
                        self.startPing(task)
                        NSLog("✅ [Signaling] Connected, joined room \(self.roomId)")
                    }
                }
                self.receive(task)
            }
        }
    }

    private func receive(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            self?.onMain {
                guard let self = self, task === self.task, !self.stopped else { return }
                switch result {
                case .success(.string(let text)):
                    self.onServerMessage(text)
                    self.receive(task)
                case .success(.data(let data)):
                    if let text = String(data: data, encoding: .utf8) { self.onServerMessage(text) }
                    self.receive(task)
                case .success:
                    self.receive(task)
                case .failure(let error):
                    self.lost(task, why: error.localizedDescription)
                }
            }
        }
    }

    private func startPing(_ task: URLSessionWebSocketTask) {
        pingTimer?.invalidate()
        pingTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            task.sendPing { error in
                guard let error = error else { return }
                self?.onMain { self?.lost(task, why: "ping: \(error.localizedDescription)") }
            }
        }
    }

    private func lost(_ task: URLSessionWebSocketTask, why: String) {
        guard task === self.task else { return }
        NSLog("⚠️ [Signaling] Socket lost: \(why)")
        task.cancel(with: .goingAway, reason: nil)
        self.task = nil
        isOpen = false
        pingTimer?.invalidate()
        pingTimer = nil
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        guard !stopped else { return }
        let delay = min(Double(1 << min(attempt, 3)), 5.0)   // 1, 2, 4, 5, 5 ... s
        attempt += 1
        NSLog("🔁 [Signaling] Reconnecting in \(delay)s (attempt \(attempt))")
        reconnectWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.connect() }
        reconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private static func idToken(_ completion: @escaping (String?) -> Void) {
        // #17e: the login session token authenticates the socket (no Firebase login needed)
        let token = ApiAuth.token
        completion(token.isEmpty ? nil : token)
    }

    private func joinMessage() -> String {
        let peer: [String: Any] = [
            "peerId": myPeerId,
            "name": myName,
            "photo": myPhoto.isEmpty ? "user.svg" : myPhoto,
            "native": true
        ]
        return Self.json(["t": "join", "room": roomId, "peer": peer]) ?? "{}"
    }

    // MARK: - Incoming

    private func onServerMessage(_ text: String) {
        guard let data = text.data(using: .utf8),
              let m = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        switch m["t"] as? String {
        case "peers":
            onPeers(m["peers"] as? [[String: Any]] ?? [])
        case "signal":
            if let msg = m["msg"] as? [String: Any] { onSignal(msg) }
        case "error":
            NSLog("⚠️ [Signaling] Server error: \(m["error"] ?? "?")")
        default:
            break
        }
    }

    private func onPeers(_ peers: [[String: Any]]) {
        let others = peers.compactMap { p -> GroupCallPresence.Peer? in
            let id = p["peerId"] as? String ?? ""
            guard !id.isEmpty, id != myPeerId else { return nil }
            return GroupCallPresence.Peer(peerId: id, uid: p["uid"] as? String ?? "",
                                          name: p["name"] as? String ?? "", photo: p["photo"] as? String ?? "")
        }
        if delegate?.signalingService(self, peerList: others) == true { return }
        for p in peers {
            let peerId = p["peerId"] as? String ?? ""
            guard !peerId.isEmpty, peerId != myPeerId else { continue }
            if !knownPeers.contains(peerId) {
                knownPeers.insert(peerId)
                let name = p["name"] as? String ?? "Unknown"
                let photo = p["photo"] as? String ?? ""
                NSLog("👤 [Signaling] New peer joined: \(peerId) (\(name))")
                delegate?.signalingService(self, peerJoined: peerId, name: name, photo: photo)
            }
        }
        // Count includes ourselves, as before: 0 means the room was closed.
        NSLog("📞 [Signaling] Peers in room: \(peers.count)")
        if peers.isEmpty {
            NSLog("📞 [Signaling] Peer count dropped to 0 — other side ended call")
            delegate?.signalingServicePeerCountDroppedToZero(self)
        }
    }

    private func onSignal(_ json: [String: Any]) {
        let receiver = json["receiver"] as? String ?? ""
        guard receiver == myPeerId || receiver == "all" else { return }
        let sender = json["sender"] as? String ?? ""
        let typeStr = json["type"] as? String ?? ""
        guard let type = SignalingMessageType(rawValue: typeStr) else { return }
        NSLog("📨 [Signaling] Received \(typeStr) from \(sender)")

        switch type {
        case .offer:
            if let sdp = json["sdp"] as? String {
                delegate?.signalingService(self, didReceiveOffer: sdp, fromPeer: sender)
            }
        case .answer:
            if let sdp = json["sdp"] as? String {
                delegate?.signalingService(self, didReceiveAnswer: sdp, fromPeer: sender)
            }
        case .candidate:
            if let c = json["candidate"] as? [String: Any] {
                delegate?.signalingService(self, didReceiveICECandidate: c, fromPeer: sender)
            }
        case .candidates:
            if let arr = json["candidates"] as? [[String: Any]] {
                for c in arr { delegate?.signalingService(self, didReceiveICECandidate: c, fromPeer: sender) }
            }
        case .endCall:
            delegate?.signalingServiceReceivedEndCall(self, fromPeer: sender)
        case .cameraState:
            guard sender != myPeerId else { return }
            let cameraOff = json["cameraOff"] as? Bool ?? false
            delegate?.signalingService(self, remoteCameraStateChanged: cameraOff, fromPeer: sender)
        }
    }

    // MARK: - Outgoing

    func sendOffer(sdp: RTCSessionDescription, toPeer peerId: String) {
        sendSignal(["type": SignalingMessageType.offer.rawValue, "sender": myPeerId, "receiver": peerId, "sdp": sdp.sdp])
    }

    func sendAnswer(sdp: RTCSessionDescription, toPeer peerId: String) {
        sendSignal(["type": SignalingMessageType.answer.rawValue, "sender": myPeerId, "receiver": peerId, "sdp": sdp.sdp])
    }

    func sendICECandidate(_ candidate: RTCIceCandidate, toPeer peerId: String) {
        onMain {
            self.pendingCandidates[peerId, default: []].append(candidate)
            self.candidateBatchTimers[peerId]?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.flushCandidates(forPeer: peerId) }
            self.candidateBatchTimers[peerId] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
        }
    }

    private func flushCandidates(forPeer peerId: String) {
        guard let candidates = pendingCandidates[peerId], !candidates.isEmpty else { return }
        pendingCandidates[peerId] = nil
        candidateBatchTimers[peerId] = nil
        let arr: [[String: Any]] = candidates.map { c in
            ["candidate": c.sdp, "sdpMid": c.sdpMid ?? "", "sdpMLineIndex": c.sdpMLineIndex]
        }
        sendSignal(["type": SignalingMessageType.candidates.rawValue, "sender": myPeerId, "receiver": peerId, "candidates": arr])
        NSLog("📤 [Signaling] Sent \(candidates.count) batched candidates to \(peerId)")
    }

    func sendCameraState(cameraOff: Bool) {
        sendSignal(["type": SignalingMessageType.cameraState.rawValue, "sender": myPeerId, "receiver": "all", "cameraOff": cameraOff])
    }

    func sendEndCall() {
        sendSignal(["type": SignalingMessageType.endCall.rawValue, "sender": myPeerId, "receiver": "all"])
        NSLog("📤 [Signaling] Sent endCall to all")
    }

    private func sendSignal(_ message: [String: Any]) {
        guard let frame = Self.json(["t": "signal", "msg": message]) else { return }
        onMain {
            guard !self.stopped else { return }
            if self.isOpen { self.sendRaw(frame); return }
            if self.outbox.count >= Self.maxOutbox { self.outbox.removeFirst() }
            self.outbox.append(frame)   // sent right after the next join
        }
    }

    private func sendRaw(_ frame: String) {
        guard let task = task else { outbox.append(frame); return }
        task.send(.string(frame)) { [weak self] error in
            guard let error = error else { return }
            self?.onMain { self?.lost(task, why: "send: \(error.localizedDescription)") }
        }
    }

    // MARK: - Utility

    private func onMain(_ block: @escaping () -> Void) {
        if Thread.isMainThread { block() } else { DispatchQueue.main.async(execute: block) }
    }

    private static func json(_ obj: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
#endif
