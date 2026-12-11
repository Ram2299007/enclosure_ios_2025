import SwiftUI

/// WhatsApp-like drafts: what was typed in a chat's message box and not sent stays when you leave the chat, comes back
/// when you open it again, and the chat list shows "Draft: …". Kept on this phone only.
/// Keys: "u:<uid>" for a person, "g:<group id>" for a group. Same as Android Utils/ChatDrafts.java.
enum ChatDrafts {
    private static let store = "chat_drafts"
    private static var all: [String: String] { UserDefaults.standard.dictionary(forKey: store) as? [String: String] ?? [:] }

    static func user(_ uid: String) -> String { "u:" + uid }
    static func group(_ id: String) -> String { "g:" + id }

    static func get(_ key: String) -> String { all[key] ?? "" }

    /// Saves the text, or clears the draft when it is empty.
    static func save(_ key: String, _ text: String) {
        var d = all
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { d.removeValue(forKey: key) } else { d[key] = text }
        UserDefaults.standard.set(d, forKey: store)
    }

    /// Chat list line: "Draft: …" with the word in green and bold, or nil when there is no draft.
    static func preview(_ key: String) -> Text? {
        var t = get(key).replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return nil }
        if t.count > 30 { t = String(t.prefix(30)) + "…" }
        return Text("Draft: ").fontWeight(.bold).foregroundColor(Color(hex: "#1DAA61")) + Text(t)
    }
}
