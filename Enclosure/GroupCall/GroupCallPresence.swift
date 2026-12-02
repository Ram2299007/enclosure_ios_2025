import Foundation

/// #19: the group-call screen's link to the call's call-signal room. Presence only (who is in
/// the call, with the server-verified app uid); media goes through the LiveKit SFU. People invited
/// later join this room, see 3+ members and come straight to the group screen. Also keeps us
/// counted as a member, which the SFU token server checks. Same as Android CallSignaling used by
/// GroupCallActivity. No WebRTC here, so it also runs in the Simulator.
final class GroupCallPresence {
    struct Peer {
        let peerId: String
        let uid: String
        let name: String
        let photo: String
    }

    var onPeers: (([Peer]) -> Void)?     // others (not us); main queue

    private static let url = URL(string: "wss://turn.enclosuremessenger.com/ws/call")!
    private let roomId: String
    private let myPeerId: String
    private let myName: String
    private let myPhoto: String
    private let session = URLSession(configuration: .default)
    private var task: URLSessionWebSocketTask?
    private var stopped = true
    private var attempt = 0
    private var pingTimer: Timer?

    init(roomId: String, myPeerId: String, myName: String, myPhoto: String) {
        self.roomId = roomId
        self.myPeerId = myPeerId
        self.myName = myName
        self.myPhoto = myPhoto
    }

    func start() {
        DispatchQueue.main.async {
            self.stopped = false
            self.connect()
        }
    }

    /// Leaves the room (never removes it: the call goes on for the others).
    func stop() {
        DispatchQueue.main.async {
            guard !self.stopped else { return }
            self.stopped = true
            self.pingTimer?.invalidate()
            self.pingTimer = nil
            if let t = self.task, let leave = Self.json(["t": "leave", "removeRoom": false]) {
                t.send(.string(leave)) { _ in t.cancel(with: .normalClosure, reason: nil) }
            }
            self.task = nil
        }
    }

    private func connect() {
        guard !stopped, task == nil else { return }
        let token = ApiAuth.token
        guard !token.isEmpty else { scheduleReconnect(); return }
        var req = URLRequest(url: Self.url)
        req.setValue(token, forHTTPHeaderField: ApiAuth.header)
        let t = session.webSocketTask(with: req)
        task = t
        t.resume()
        let peer: [String: Any] = ["peerId": myPeerId, "name": myName,
                                   "photo": myPhoto.isEmpty ? "user.svg" : myPhoto, "native": true]
        if let join = Self.json(["t": "join", "room": roomId, "peer": peer]) {
            t.send(.string(join)) { [weak self] err in
                if let err = err { DispatchQueue.main.async { self?.lost(t, err.localizedDescription) } }
            }
        }
        receive(t)
        pingTimer?.invalidate()
        pingTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak t] _ in t?.sendPing { _ in } }
    }

    private func receive(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, t === self.task, !self.stopped else { return }
                switch result {
                case .failure(let e):
                    self.lost(t, e.localizedDescription)
                case .success(let msg):
                    self.attempt = 0
                    if case .string(let text) = msg { self.onMessage(text) }
                    self.receive(t)
                }
            }
        }
    }

    private func onMessage(_ text: String) {
        guard let data = text.data(using: .utf8),
              let m = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              m["t"] as? String == "peers", let peers = m["peers"] as? [[String: Any]] else { return }
        let others = peers.compactMap { p -> Peer? in
            let id = p["peerId"] as? String ?? ""
            guard !id.isEmpty, id != myPeerId else { return nil }
            return Peer(peerId: id, uid: p["uid"] as? String ?? "", name: p["name"] as? String ?? "",
                        photo: p["photo"] as? String ?? "")
        }
        onPeers?(others)
    }

    private func lost(_ t: URLSessionWebSocketTask, _ why: String) {
        guard t === task else { return }
        NSLog("⚠️ [GroupPresence] socket lost: \(why)")
        task = nil
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        guard !stopped else { return }
        let delay = min(Double(1 << min(attempt, 3)), 5)
        attempt += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.connect() }
    }

    private static func json(_ o: [String: Any]) -> String? {
        guard let d = try? JSONSerialization.data(withJSONObject: o) else { return nil }
        return String(data: d, encoding: .utf8)
    }
}
