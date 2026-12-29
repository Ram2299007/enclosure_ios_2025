import Foundation

/// One room on our realtime WebSocket server (wss://turn.enclosuremessenger.com/ws/call,
/// pm2 "call-signal"). Joins on connect, reconnects and rejoins on its own, and delivers the
/// room's peer list and signals on the main queue. Same protocol as Android RealtimeRoom.
final class RealtimeRoom {
    private static let url = URL(string: "wss://turn.enclosuremessenger.com/ws/call")!

    var onPeers: (([[String: Any]]) -> Void)?
    var onSignal: (([String: Any]) -> Void)?

    private let roomId: String
    private let peerInfo: [String: Any]   // must contain "peerId"
    private let session = URLSession(configuration: .default)
    private var task: URLSessionWebSocketTask?
    private var isOpen = false
    private var stopped = true
    private var attempt = 0
    private var reconnectWork: DispatchWorkItem?
    private var pingTimer: Timer?

    init(roomId: String, peerInfo: [String: Any]) {
        self.roomId = roomId
        self.peerInfo = peerInfo
    }

    /// Main queue.
    func start() {
        guard stopped else { return }
        stopped = false
        connect()
    }

    /// Main queue. Leaves the room and closes the socket.
    func stop() {
        guard !stopped else { return }
        stopped = true
        reconnectWork?.cancel()
        pingTimer?.invalidate()
        pingTimer = nil
        if let task = task {
            if isOpen {
                task.send(.string("{\"t\":\"leave\",\"removeRoom\":false}")) { _ in
                    task.cancel(with: .normalClosure, reason: nil)
                }
            } else {
                task.cancel(with: .normalClosure, reason: nil)
            }
        }
        task = nil
        isOpen = false
    }

    /// Main queue. Sends now if connected, otherwise drops it (callers resend state).
    @discardableResult
    func send(_ msg: [String: Any], volatile: Bool) -> Bool {
        guard !stopped, isOpen, let task = task else { return false }
        var frame: [String: Any] = ["t": "signal", "msg": msg]
        if volatile { frame["volatile"] = true }
        guard let text = Self.json(frame) else { return false }
        task.send(.string(text)) { [weak self] error in
            guard error != nil else { return }
            DispatchQueue.main.async { self?.lost(task) }
        }
        return true
    }

    // MARK: - Connection

    private func connect() {
        guard !stopped, task == nil else { return }
        Self.idToken { [weak self] token in
            DispatchQueue.main.async {
                guard let self = self, !self.stopped, self.task == nil else { return }
                guard let token = token else { self.scheduleReconnect(); return }
                var request = URLRequest(url: Self.url)
                request.setValue(token, forHTTPHeaderField: ApiAuth.header)
                let task = self.session.webSocketTask(with: request)
                self.task = task
                task.resume()
                let join = Self.json(["t": "join", "room": self.roomId, "peer": self.peerInfo]) ?? "{}"
                task.send(.string(join)) { error in
                    DispatchQueue.main.async {
                        guard task === self.task, !self.stopped else { return }
                        if error != nil { self.lost(task); return }
                        self.isOpen = true
                        self.attempt = 0
                        self.startPing(task)
                    }
                }
                self.receive(task)
            }
        }
    }

    private func receive(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, task === self.task, !self.stopped else { return }
                switch result {
                case .success(let message):
                    var text: String?
                    switch message {
                    case .string(let s): text = s
                    case .data(let d): text = String(data: d, encoding: .utf8)
                    @unknown default: text = nil
                    }
                    if let text = text { self.handle(text) }
                    self.receive(task)
                case .failure:
                    self.lost(task)
                }
            }
        }
    }

    private func handle(_ text: String) {
        guard let data = text.data(using: .utf8),
              let m = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        switch m["t"] as? String {
        case "peers": onPeers?(m["peers"] as? [[String: Any]] ?? [])
        case "signal": if let msg = m["msg"] as? [String: Any] { onSignal?(msg) }
        default: break
        }
    }

    private func startPing(_ task: URLSessionWebSocketTask) {
        pingTimer?.invalidate()
        pingTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            task.sendPing { error in
                guard error != nil else { return }
                DispatchQueue.main.async { self?.lost(task) }
            }
        }
    }

    private func lost(_ task: URLSessionWebSocketTask) {
        guard task === self.task else { return }
        task.cancel(with: .goingAway, reason: nil)
        self.task = nil
        isOpen = false
        pingTimer?.invalidate()
        pingTimer = nil
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        guard !stopped else { return }
        let delay = min(Double(1 << min(attempt, 3)), 5.0)
        attempt += 1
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

    private static func json(_ obj: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// "typing..." for a 1:1 chat over our WebSocket server (replaces chats/{room}/typing in
/// Firebase). Both sides join room "typing:<lower uid>_<higher uid>" while the chat is open;
/// same scheme as Android TypingChannel.
///
/// Signal: {"type":"typing","uid","name","on"}. While typing, "on" is repeated every 3 s;
/// the receiver hides the indicator after 6 s without one, so a dropped connection can't
/// leave "typing..." stuck. Main queue only.
final class TypingChannel {
    private static let refreshInterval: TimeInterval = 3
    private static let hideAfter: TimeInterval = 6

    private let myUid: String
    private let myName: String
    private let otherUid: String
    private let onRemoteTyping: (_ uid: String, _ name: String, _ typing: Bool) -> Void
    private let room: RealtimeRoom

    private var localTyping = false
    private var lastSentAt: Date?
    private var remoteShown = false
    private var remoteName = ""
    private var hideWork: DispatchWorkItem?

    init(myUid: String, myName: String, otherUid: String,
         onRemoteTyping: @escaping (_ uid: String, _ name: String, _ typing: Bool) -> Void) {
        self.myUid = myUid
        self.myName = myName
        self.otherUid = otherUid
        self.onRemoteTyping = onRemoteTyping
        // A user may have the same chat open on two devices: make each connection unique.
        let peerId = "\(myUid):\(UUID().uuidString.prefix(8).lowercased())"
        room = RealtimeRoom(roomId: TypingChannel.roomFor(myUid, otherUid),
                            peerInfo: ["peerId": peerId, "name": myName])
        room.onPeers = { [weak self] peers in
            guard let self = self, self.remoteShown else { return }
            let otherHere = peers.contains { ($0["peerId"] as? String)?.hasPrefix("\(self.otherUid):") == true }
            if !otherHere { self.setRemote(false) }   // they left the chat screen
        }
        room.onSignal = { [weak self] msg in
            guard let self = self, msg["type"] as? String == "typing",
                  let uid = msg["uid"] as? String, !uid.isEmpty, uid != self.myUid else { return }
            self.remoteName = msg["name"] as? String ?? ""
            self.setRemote(msg["on"] as? Bool ?? false)
        }
    }

    static func roomFor(_ a: String, _ b: String) -> String {
        // Same ordering as Java String.compareTo for these numeric-string uids.
        return "typing:" + (a <= b ? "\(a)_\(b)" : "\(b)_\(a)")
    }

    func start() { room.start() }

    func stop() {
        setLocalTyping(false)
        room.stop()
        setRemote(false)
    }

    /// Call on every keystroke (true) and when the user stops, sends or leaves (false).
    func setLocalTyping(_ typing: Bool) {
        if typing {
            let due = lastSentAt.map { Date().timeIntervalSince($0) >= Self.refreshInterval } ?? true
            if !localTyping || due {
                if send(true) { lastSentAt = Date() }
            }
            localTyping = true
        } else if localTyping {
            send(false)
            localTyping = false
            lastSentAt = nil
        }
    }

    @discardableResult
    private func send(_ on: Bool) -> Bool {
        // Also to the other user's inbox socket, so their chat list shows "typing" too.
        InboxClient.shared.typing(to: otherUid, on: on)
        room.send(["type": "typing", "receiver": "all", "uid": myUid, "name": myName, "on": on], volatile: true)
        return true   // the inbox copy is sent even when the room is not open yet
    }

    private func setRemote(_ typing: Bool) {
        hideWork?.cancel()
        if typing {
            let work = DispatchWorkItem { [weak self] in self?.setRemote(false) }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.hideAfter, execute: work)
        }
        guard typing != remoteShown else { return }
        remoteShown = typing
        onRemoteTyping(otherUid, remoteName, typing)
    }
}
