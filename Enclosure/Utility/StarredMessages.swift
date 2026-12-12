import Foundation

/// Starred messages, like WhatsApp: long-press → Star; a ★ next to the time; the chat menu lists them.
/// Kept on this phone ("<chat uid>|<message id>" → when it was starred). Same as Android Utils/StarredMessages.java.
enum StarredMessages {
    private static let store = "starred_messages"
    private static var all: [String: Double] { UserDefaults.standard.dictionary(forKey: store) as? [String: Double] ?? [:] }

    static func isStarred(chat: String, id: String) -> Bool { all[chat + "|" + id] != nil }

    /// Stars or unstars; returns the new state.
    @discardableResult static func toggle(chat: String, id: String) -> Bool {
        var d = all; let k = chat + "|" + id
        let now = d[k] == nil
        if now { d[k] = Date().timeIntervalSince1970 } else { d.removeValue(forKey: k) }
        UserDefaults.standard.set(d, forKey: store)
        return now
    }

    /// The chat of a 1:1 message: the other person.
    static func chatOf(_ m: ChatMessage) -> String { m.uid == Constant.SenderIdMy ? m.receiverId : m.uid }
}
