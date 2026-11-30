import SwiftUI

/// #18f: shows the safety number of a 1:1 chat so the two people can compare it.
struct SafetyNumberView: View {
    let peerUid: String
    let peerName: String
    @Environment(\.dismiss) private var dismiss
    @State private var text = "…"

    private var name: String { peerName.isEmpty ? "your contact" : peerName }

    var body: some View {
        VStack(spacing: 24) {
            Text("Verify security code")
                .font(.custom("Inter18pt-SemiBold", size: 19))
                .foregroundColor(Color("TextColor"))
                .padding(.top, 28)
            Text(text)
                .font(.system(size: 20, weight: .bold, design: .monospaced))
                .multilineTextAlignment(.center)
                .lineSpacing(6)
                .foregroundColor(Color("TextColor"))
                .textSelection(.enabled)
            Text("Compare this number with \(name)'s phone. If it is the same on both phones, your messages are end-to-end encrypted with each other's real keys and nobody, not even Enclosure, can read them.\n\nIf the number changes later, one of you reinstalled the app or changed phone.")
                .font(.custom("Inter18pt-Regular", size: 14))
                .foregroundColor(Color("TextColor").opacity(0.8))
                .multilineTextAlignment(.leading)
            Spacer()
            Button("OK") { dismiss() }
                .font(.custom("Inter18pt-SemiBold", size: 16))
                .padding(.bottom, 20)
        }
        .padding(.horizontal, 24)
        .background(Color("BackgroundColor").ignoresSafeArea())
        .onAppear(perform: load)
    }

    private func load() {
        let uid = peerUid
        let who = name
        DispatchQueue.global(qos: .userInitiated).async {
            let myUid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
            var result: String
            do {
                if let theirs = try E2EKeys.publicKey(of: uid) {
                    if let mine = E2EKeys.myPublicKey(), !myUid.isEmpty {
                        result = SafetyNumber.pretty(SafetyNumber.of(myUid, mine, uid, theirs))
                    } else {
                        result = "Your encryption key is not ready yet. Try again in a moment."
                    }
                } else {
                    result = "\(who) is on an older version of the app without end-to-end encryption."
                }
            } catch {
                result = "Could not load the code. Check your internet connection."
            }
            DispatchQueue.main.async { text = result }
        }
    }
}
