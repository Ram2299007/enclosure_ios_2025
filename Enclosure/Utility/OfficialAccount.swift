import SwiftUI

/// The official Enclosure account: one fixed uid, which nobody can sign in as. Only this uid gets
/// the blue tick, so no other account can show it. Same rules as Android Utils/OfficialAccount.java.
enum OfficialAccount {
    static let uid = "1"
    static let name = "Enclosure"
    static let note = "This is the official Enclosure account. Only Enclosure can send messages here."

    static func `is`(_ uid: String) -> Bool { uid == Self.uid }

    /// Enclosure's Instagram (shown on its profile instead of the caption).
    static let instagram = "Enclosureforworld"

    /// https://www.instagram.com/<handle>/ — opens the Instagram app when it is installed (universal link).
    static func instagramURL(_ handle: String) -> URL? {
        let h = handle.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return h.isEmpty ? nil : URL(string: "https://www.instagram.com/\(h)/")
    }

    /// The only @handles that become Instagram links in Enclosure's messages; any other @word stays plain text.
    private static let linkedHandles: Set<String> = ["powerfulnext", "enclosureforworld"]

    private static let handle = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9._])@([A-Za-z0-9._]{1,30})")

    /// Text of a message: from the official account, @powerfulnext and @Enclosureforworld link to Instagram (only these two).
    static func linked(_ text: String, from senderUid: String) -> AttributedString {
        var a = AttributedString(text)
        guard Self.is(senderUid), text.contains("@"), let re = handle else { return a }
        let ns = text as NSString
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let r = Range(m.range, in: text), let ar = Range(r, in: a),
                  linkedHandles.contains(ns.substring(with: m.range(at: 1)).lowercased()),
                  let url = instagramURL(ns.substring(with: m.range(at: 1))) else { continue }
            a[ar].link = url
            a[ar].foregroundColor = Color(red: 0, green: 0.64, blue: 0.91)
        }
        return a
    }
}

/// The blue tick, next to the name of the official account (nothing for everyone else).
struct OfficialBadge: View {
    let uid: String
    var size: CGFloat = 17

    var body: some View {
        if OfficialAccount.is(uid) {
            Image("official_badge")
                .renderingMode(.original)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .padding(.leading, 4)
                .accessibilityLabel("Verified")
        }
    }
}
