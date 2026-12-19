import Foundation

extension Notification.Name {
    /// Posted by InboxClient for a call signal. userInfo: from, type, video (Bool), roomId, ts (server ms, Int64).
    static let callSignal = Notification.Name("CallSignals.signal")
}

/// Call signals between two phones before a call connects (roadmap #16h-2), shared with Android
/// (com.enclosure.voicecall.CallSignals): "cancel" (the caller hung up while it was ringing) and
/// "decline" (the callee said no). They travel through the realtime inbox as kind "call" with
/// body {type, video, roomId} (they used to be Firebase removeCallNotification entries, and iOS
/// never sent a decline). Signals older than two minutes are ignored.
enum CallSignals {
    static let cancel = "cancel"
    static let decline = "decline"
    /// Caller -> the callee's browsers (Enclosure Web): a call is ringing (the push reaches only the phone).
    static let ring = "ring"
    /// Server -> the callee's other devices: the call was answered or declined on one of them.
    static let answered = "answered"
    private static let staleSeconds: TimeInterval = 120

    static func send(to uid: String, type: String, video: Bool, roomId: String) {
        let to = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !to.isEmpty else { return }
        InboxClient.shared.sendEvent(to: to, kind: "call",
                                     body: ["type": type, "video": video, "roomId": roomId,
                                            "modelId": roomId.isEmpty ? type : roomId])
        NSLog("📞 [CallSignals] sent \(type) to \(to) room \(roomId)")
    }

    /// Runs action once (main thread) when a matching signal arrives: same type and video, from
    /// `from` (when given), for `roomId` (when both sides know it). Keep the token to stop().
    @discardableResult
    static func once(type: String, video: Bool, from: String?, roomId: String?,
                     action: @escaping () -> Void) -> NSObjectProtocol {
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(forName: .callSignal, object: nil, queue: .main) { note in
            guard let info = note.userInfo, info["type"] as? String == type,
                  (info["video"] as? Bool ?? false) == video else { return }
            if let f = from, !f.isEmpty, info["from"] as? String != f { return }
            let room = info["roomId"] as? String ?? ""
            if let r = roomId, !r.isEmpty, !room.isEmpty, r != room { return }
            let ts = Double(info["ts"] as? Int64 ?? 0)
            if abs(Date().timeIntervalSince1970 * 1000 - ts) > staleSeconds * 1000 { return }
            stop(token)
            token = nil
            action()
        }
        InboxClient.shared.start()   // the call may have been pushed while the inbox was not connected
        return token!
    }

    static func stop(_ token: NSObjectProtocol?) {
        if let t = token { NotificationCenter.default.removeObserver(t) }
    }
}
