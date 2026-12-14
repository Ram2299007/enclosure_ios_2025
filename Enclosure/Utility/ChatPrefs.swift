import Foundation

/// Pin, Mute and Archive for chats, like WhatsApp. Kept on this phone in the app group (the notification extension
/// reads Mute), keys "u:<uid>" (same as ChatDrafts). Pinned chats stay on top (up to 3, latest pin first); a muted
/// chat's notifications come silently until the mute ends; an archived chat leaves the list for "Archived".
/// Same as Android Utils/ChatPrefs.java.
enum ChatPrefs {
    static let maxPins = 3
    static let muteAlways = Double.greatestFiniteMagnitude
    private static var d: UserDefaults { UserDefaults(suiteName: "group.com.enclosure.data") ?? .standard }

    static func user(_ uid: String) -> String { "u:" + uid }

    /// The chat list is showing "Archived" (the long-press menu then offers Unarchive).
    static var viewingArchived = false
    /// Posted after a pin / mute / archive change, so the chat list redraws.
    static let changed = Notification.Name("ChatPrefs.changed")
    static func notify() { NotificationCenter.default.post(name: changed, object: nil) }

    // pin
    static func isPinned(_ key: String) -> Bool { d.double(forKey: "pin:" + key) > 0 }
    private static var pinCount: Int { d.dictionaryRepresentation().keys.filter { $0.hasPrefix("pin:") }.count }
    /// false when 3 chats are already pinned
    @discardableResult static func setPinned(_ key: String, _ pin: Bool) -> Bool {
        if pin && !isPinned(key) && pinCount >= maxPins { return false }
        if pin { d.set(Date().timeIntervalSince1970, forKey: "pin:" + key) } else { d.removeObject(forKey: "pin:" + key) }
        return true
    }

    // mute
    static func isMuted(_ key: String) -> Bool {
        let until = d.double(forKey: "mute:" + key)
        if until == 0 { return false }
        if until < Date().timeIntervalSince1970 { d.removeObject(forKey: "mute:" + key); return false }
        return true
    }
    /// seconds: 8 hours, 1 week, or muteAlways
    static func mute(_ key: String, seconds: Double) {
        d.set(seconds == muteAlways ? muteAlways : Date().timeIntervalSince1970 + seconds, forKey: "mute:" + key)
    }
    static func unmute(_ key: String) { d.removeObject(forKey: "mute:" + key) }

    // archive
    static func isArchived(_ key: String) -> Bool { d.bool(forKey: "arch:" + key) }
    static func setArchived(_ key: String, _ archived: Bool) {
        if archived { d.set(true, forKey: "arch:" + key); d.removeObject(forKey: "pin:" + key) }   // archiving unpins
        else { d.removeObject(forKey: "arch:" + key) }
    }
    static var archivedCount: Int { d.dictionaryRepresentation().keys.filter { $0.hasPrefix("arch:u:") }.count }

    /// The main list without archived chats (pinned first, latest pin first), or only the archived ones.
    static func arrange(_ chats: [UserActiveContactModel], archivedView: Bool) -> [UserActiveContactModel] {
        let chats = archivedView ? chats : withSelfChat(chats)
        let shown = chats.filter { isArchived(user($0.uid)) == archivedView }
        if archivedView { return shown }
        let pinned = shown.filter { isPinned(user($0.uid)) }
            .sorted { d.double(forKey: "pin:" + user($0.uid)) > d.double(forKey: "pin:" + user($1.uid)) }
        return pinned + shown.filter { !isPinned(user($0.uid)) }
    }

    /// The quote at the top of your own "(You)" chat (app only, never a stored message).
    static let selfQuote = "There is more in me even to see for me. Yes, I am talking to me."

    /// Your own "(You)" chat is always in the list, like the official Enclosure chat, even on a new
    /// account that never wrote to itself. Until you do, its preview is the quote.
    static func withSelfChat(_ chats: [UserActiveContactModel]) -> [UserActiveContactModel] {
        let me = Constant.SenderIdMy
        guard !chats.isEmpty, !me.isEmpty, me != "0", !chats.contains(where: { $0.uid == me }) else { return chats }
        let ud = UserDefaults.standard
        let selfChat = UserActiveContactModel(
            photo: ud.string(forKey: Constant.profilePic) ?? "",
            fullName: Constant.currentUserName,
            mobileNo: ud.string(forKey: Constant.PHONE_NUMBERKEY) ?? "",
            caption: "", uid: me, sentTime: "", dataType: Constant.Text, message: selfQuote,
            fToken: ud.string(forKey: Constant.FCM_TOKEN) ?? "", notification: 0, msgLimit: 0,
            deviceType: "2", messageId: "", createdAt: "", themeColor: Constant.themeColor)
        return chats + [selfChat]
    }

    /// Chat list preview: your own chat with nothing in it yet shows the quote.
    static func rowPreview(_ text: String, uid: String) -> String {
        if uid == Constant.SenderIdMy && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return selfQuote }
        return text
    }
}
