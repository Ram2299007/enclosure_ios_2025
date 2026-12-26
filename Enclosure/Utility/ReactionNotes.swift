import Foundation

/// The newest reaction in a chat, shown as the chat list's last line
/// ("You reacted 👍 to "…"" / "Reacted 👍 to "…"") until a newer message arrives, as Android and Enclosure Web.
enum ReactionNotes {
    private static let key = "reaction_notes"

    /// The emoji `who` put on a message, or nil.
    static func emojiOf(_ emojis: [[String: String]], _ who: String) -> String? {
        let e = emojis.first { ($0["name"] ?? "") == who }?["emoji"] ?? ""
        return e.isEmpty ? nil : e
    }

    /// Remember (emoji) or forget (nil) a reaction in `chat`.
    static func note(chat: String, mine: Bool, modelId: String, emoji: String?) {
        guard !chat.isEmpty, !modelId.isEmpty else { return }
        var all = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        if let emoji = emoji {
            guard let msg = LocalMessageStore.shared.getMessage(chatUid: chat, modelId: modelId) else { return }
            let last = LocalMessageStore.shared.page(chatUid: chat, limit: 1).first?["modelId"] as? String ?? ""
            all[chat] = ["mine": mine, "emoji": emoji, "modelId": modelId, "on": preview(msg), "lastId": last]
        } else {
            // removing: only clear the line if it was about this same reaction
            guard let n = all[chat] as? [String: Any], n["modelId"] as? String == modelId,
                  n["mine"] as? Bool == mine else { return }
            all.removeValue(forKey: chat)
        }
        UserDefaults.standard.set(all, forKey: key)
    }

    /// The reaction line for the chat list, or nil once a newer message came.
    static func line(_ chat: String) -> String? {
        guard let n = (UserDefaults.standard.dictionary(forKey: key) ?? [:])[chat] as? [String: Any],
              let emoji = n["emoji"] as? String, let lastId = n["lastId"] as? String else { return nil }
        let last = LocalMessageStore.shared.page(chatUid: chat, limit: 1).first?["modelId"] as? String ?? ""
        guard last == lastId else { return nil }
        var on = n["on"] as? String ?? ""
        if on.count > 40 { on = String(on.prefix(40)) + "…" }
        return ((n["mine"] as? Bool ?? false) ? "You reacted " : "Reacted ") + emoji + " to \"" + on + "\""
    }

    private static func preview(_ m: [String: Any]) -> String {
        switch m["dataType"] as? String ?? "" {
        case "img": return "Photo"
        case "video": return "Video"
        case "contact": return "Contact"
        case "voiceAudio": return "Voice message"
        case "doc": return "Document"
        default:
            return LocationBubble.label(m["message"] as? String ?? "")
                .replacingOccurrences(of: "\n", with: " ")
        }
    }
}
