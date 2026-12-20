import Foundation

/// Calls in the chat, like WhatsApp: "Missed voice call", "Voice call · 2:15", "Video call · No answer",
/// and "Ongoing voice call" while the call is on. Each phone keeps its own entries (only in this phone's
/// history, never sent to the other person or stored on the server), one per call (model id "call_" + room),
/// so the ongoing entry is replaced by the final one when the call ends. Same as Android CallEvents.
enum CallEvents {
    static let idPrefix = "call_"

    enum State { case ongoing, answered, missed, noAnswer }

    private static var started: [String: Int64] = [:]
    private static let lock = NSLock()

    static func isCall(_ modelId: String?) -> Bool { modelId?.hasPrefix(idPrefix) ?? false }

    /// The server call log (Calls / Video Call tabs, also Enclosure Web), as Android writes it:
    /// create_group_calling with calling_flag 0 = I called, 1 = I answered, 2 = missed;
    /// call_type 1 = voice, 2 = video; start_time = end_time = now ("hh:mm:ss AM").
    static func logToServer(otherUid: String, video: Bool, flag: String) {
        let myUid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        guard !myUid.isEmpty, !otherUid.isEmpty, otherUid != myUid else { return }
        let now = Date()
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        let time = DateFormatter()
        time.locale = Locale(identifier: "en_US_POSIX")
        time.dateFormat = "hh:mm:ss a"
        let t = time.string(from: now)
        ApiService.create_group_calling(uid: myUid, friendId: otherUid, invitedFriendList: "", date: day.string(from: now),
                                        startTime: t, callingFlag: flag, endTime: t, callType: video ? "2" : "1") { ok, message in
            NSLog("📞 [CallLog] create_group_calling flag=\(flag) video=\(video): ok=\(ok) \(message)")
        }
    }
    static func isVideo(_ text: String) -> Bool { text.hasPrefix("📹") }
    static func isOngoing(_ text: String) -> Bool { text.contains("Ongoing ") }
    static func isMissed(_ text: String) -> Bool { text.contains("Missed ") }

    /// When this call began on this phone (first time asked), so the entry keeps its place.
    static func startedAt(_ roomId: String) -> Int64 {
        lock.lock(); defer { lock.unlock() }
        if let t = started[roomId] { return t }
        let t = Int64(Date().timeIntervalSince1970 * 1000)
        if !roomId.isEmpty { started[roomId] = t }
        return t
    }

    /// The bubble text: first line the title, second line the detail.
    static func text(video: Bool, state: State, seconds: Int) -> String {
        let kind = video ? "video call" : "voice call"
        let icon = video ? "📹 " : "📞 "
        switch state {
        case .ongoing:  return icon + "Ongoing " + kind + "\nTap to return"
        case .missed:   return icon + "Missed " + kind + "\nTap to call back"
        case .noAnswer: return icon + kind.prefix(1).uppercased() + kind.dropFirst() + "\nNo answer"
        case .answered: return icon + kind.prefix(1).uppercased() + kind.dropFirst() + "\n" + duration(seconds)
        }
    }

    /// Chat list / quote preview: the first line ("📞 Missed voice call").
    static func preview(_ text: String) -> String {
        text.components(separatedBy: "\n").first ?? text
    }

    private static func duration(_ s: Int) -> String {
        let s = max(0, s)
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    /// Saves (or replaces) the entry for this call in the chat with otherUid and tells open screens.
    static func record(otherUid: String, roomId: String, video: Bool, outgoing: Bool, state: State, seconds: Int) {
        let me = Constant.SenderIdMy
        guard !otherUid.isEmpty, !me.isEmpty, me != "0", me != otherUid else { return }
        let ts = startedAt(roomId)
        let id = idPrefix + (roomId.isEmpty ? String(ts) : roomId)
        let date = Date(timeIntervalSince1970: Double(ts) / 1000)
        let tf = DateFormatter(); tf.dateFormat = "hh:mm a"
        let df = DateFormatter(); df.dateFormat = "dd MMMM yyyy"
        let from = outgoing ? me : otherUid
        let body: [String: Any] = [
            "uid": from, "message": text(video: video, state: state, seconds: seconds),
            "time": tf.string(from: date), "document": "", "dataType": Constant.Text, "extension": "",
            "name": "", "phone": "", "micPhoto": "", "miceTiming": "", "userName": "",
            "replytextData": "", "replyKey": "", "replyType": "", "replyOldData": "", "replyCrtPostion": "",
            "modelId": id, "receiverUid": outgoing ? otherUid : me, "forwaredKey": "", "groupName": "",
            "docSize": "", "fileName": "", "thumbnail": "", "fileNameThumbnail": "", "caption": "",
            "notification": 0, "currentDate": df.string(from: date),
            "emojiModel": [["name": "", "emoji": ""]], "emojiCount": "", "timestamp": ts,
            "imageWidth": "", "imageHeight": "", "aspectRatio": "", "selectionCount": "1",
            "selectionBunch": [Any](), "receiverLoader": 0
        ]
        LocalMessageStore.shared.put(chatUid: otherUid, modelId: id, fromUid: from, ts: ts,
                                     status: outgoing ? LocalMessageStore.statusDelivered : LocalMessageStore.statusReceived,
                                     body: body)
        let info: [String: Any] = ["chatUids": [otherUid], "changed": [id], "removed": [String]()]
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .inboxUpdated, object: nil, userInfo: info)
        }
    }

    /// An incoming call: "Missed …" in the chat unless this call already has an entry.
    static func recordMissedIfNew(callerUid: String, roomId: String, video: Bool) {
        guard !callerUid.isEmpty, !roomId.isEmpty else { return }
        if LocalMessageStore.shared.getMessage(chatUid: callerUid, modelId: idPrefix + roomId) != nil { return }
        record(otherUid: callerUid, roomId: roomId, video: video, outgoing: false, state: .missed, seconds: 0)
    }
}

import SwiftUI

extension Notification.Name {
    /// Tap on a call in the chat: call this person again (userInfo "video": Bool).
    static let callBackFromChat = Notification.Name("CallEvents.callBackFromChat")
    /// Tap on an ongoing call in the chat: back to the call screen (userInfo "video": Bool).
    static let returnToActiveCall = Notification.Name("CallEvents.returnToActiveCall")
}

/// A call in the chat (CallEvents): bold title ("Missed voice call" in red), smaller detail line;
/// tap calls back, or returns to the call while it is on. Same as Android CallBubble.
struct CallBubbleView: View {
    let text: String
    let textColor: Color
    var background: Color? = nil   // nil: the caller sets it (receiver glass)

    var body: some View {
        let video = CallEvents.isVideo(text)
        let live = CallEvents.isOngoing(text) && ActiveCallManager.shared.hasActiveCall
        let shown = CallEvents.isOngoing(text) && !live
            ? (video ? "📹 Video call\nEnded" : "📞 Voice call\nEnded")   // the app stopped during the call
            : text
        let lines = shown.components(separatedBy: "\n")
        VStack(alignment: .leading, spacing: 2) {
            Text(lines.first ?? "")
                .font(.custom("Inter18pt-SemiBold", size: 15))
                .foregroundColor(CallEvents.isMissed(shown) ? Color(hex: "#E53935") : textColor)
            if lines.count > 1 {
                Text(lines[1])
                    .font(.custom("Inter18pt-Regular", size: 12))
                    .foregroundColor(textColor.opacity(0.85))
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 7)
        .background(background.map { RoundedRectangle(cornerRadius: 20).fill($0) })
        .contentShape(Rectangle())
        .onTapGesture {
            NotificationCenter.default.post(name: live ? .returnToActiveCall : .callBackFromChat,
                                            object: nil, userInfo: ["video": video])
        }
    }
}
