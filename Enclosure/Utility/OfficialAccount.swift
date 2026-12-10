import SwiftUI

/// The official Enclosure account: one fixed uid, which nobody can sign in as. Only this uid gets
/// the blue tick, so no other account can show it. Same rules as Android Utils/OfficialAccount.java.
enum OfficialAccount {
    static let uid = "1"
    static let name = "Enclosure"
    static let note = "This is the official Enclosure account. Only Enclosure can send messages here."

    static func `is`(_ uid: String) -> Bool { uid == Self.uid }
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
