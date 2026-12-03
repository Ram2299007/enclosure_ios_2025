import SwiftUI

/// #12 After login, like WhatsApp: when this phone has no chats yet, look for this account's
/// iCloud backup and offer to restore it (Android: RestoreBackupActivity with Google Drive).
/// Shown once per account (ICloudBackup.shouldOfferRestore / markRestoreOffered).
struct RestoreBackupView: View {
    let onFinish: () -> Void

    enum Phase { case searching, found(ICloudBackup.Info), notFound, unavailable(String), restoring, done(String), failed(String) }

    @State private var phase = Phase.searching
    @State private var secret = ""
    @State private var progress = ""
    @State private var wrong = false
    @State private var confirmSkip = false

    private let blue = Color(red: 0, green: 0.64, blue: 0.91)

    var body: some View {
        VStack(spacing: 18) {
            Spacer().frame(height: 30)
            Image(systemName: "icloud.and.arrow.down")
                .font(.system(size: 54, weight: .regular)).foregroundColor(blue)
            Text(title).font(.system(size: 20, weight: .semibold)).foregroundColor(Color("TextColor"))
            content
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color("background_color").ignoresSafeArea())
        .onAppear(perform: search)
        .alert("Skip restoring?", isPresented: $confirmSkip) {
            Button("Skip", role: .destructive) { finish() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("If you skip, your messages and media from iCloud won't be restored now. You can restore later in Settings > Chat backup.")
        }
    }

    private var title: String {
        switch phase {
        case .searching: return "Looking for backups"
        case .found: return "Restore backup"
        case .notFound: return "No backup found"
        case .unavailable: return "iCloud not available"
        case .restoring: return "Restoring"
        case .done: return "Restore complete"
        case .failed: return "Restore failed"
        }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .searching:
            ProgressView()
            note("Searching your iCloud...")
        case .found(let info):
            note("Last backup: \(ChatBackupView.describe(info.date)) · \(ChatBackupView.size(info.size))")
            note("Your backup is end-to-end encrypted. Enter its password. Forgot it? Enter your 64-digit recovery code instead.")
            SecureField("Password or 64-digit recovery code", text: $secret)
                .textContentType(.password)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10).stroke(wrong ? Color.red : Color.secondary.opacity(0.4)))
            if wrong { Text("That password doesn't open this backup.").font(.system(size: 13)).foregroundColor(.red) }
            primary("Restore") { restore(info) }.disabled(secret.isEmpty)
            Button("Skip") { confirmSkip = true }.foregroundColor(.secondary)
        case .notFound:
            note("There is no Enclosure backup in your iCloud for this account.")
            primary("Continue") { finish() }
        case .unavailable(let why):
            note(why)
            primary("Try again") { search() }
            Button("Skip") { finish() }.foregroundColor(.secondary)
        case .restoring:
            ProgressView()
            note(progress.isEmpty ? "Restoring your messages and media... keep the app open." : progress)
        case .done(let s):
            note(s)
            primary("Continue") { finish() }
        case .failed(let s):
            note(s)
            primary("Try again") { search() }
            Button("Skip") { finish() }.foregroundColor(.secondary)
        }
    }

    private func note(_ s: String) -> some View {
        Text(s).font(.system(size: 14)).foregroundColor(.secondary).multilineTextAlignment(.center)
    }

    private func primary(_ t: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(t).font(.system(size: 15, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 46)
                .background(Capsule().fill(blue)).foregroundColor(.white)
        }
    }

    private func search() {
        phase = .searching
        guard ICloudBackup.isSignedIn else {
            phase = .unavailable("Sign in to iCloud in the iPhone Settings (with iCloud Drive on) to restore your backup, or skip.")
            return
        }
        ICloudBackup.find { r in
            switch r {
            case .success(let info?): phase = .found(info)
            case .success(nil): phase = .notFound
            case .failure(let e): phase = .unavailable(e.localizedDescription)
            }
        }
    }

    private func restore(_ info: ICloudBackup.Info) {
        let s = secret
        wrong = false
        progress = ""
        phase = .restoring
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let r = try ICloudBackup.restore(info, secret: s) { p in DispatchQueue.main.async { progress = p } }
                DispatchQueue.main.async {
                    secret = ""
                    NotificationCenter.default.post(name: .inboxUpdated, object: nil, userInfo: ["chatUids": [String]()])
                    phase = .done("Restored \(r.messages) messages and \(r.media) media files.")
                }
            } catch ChatBackup.Failure.wrongPassword {
                DispatchQueue.main.async { wrong = true; phase = .found(info) }
            } catch {
                DispatchQueue.main.async { phase = .failed(error.localizedDescription) }
            }
        }
    }

    private func finish() {
        ICloudBackup.markRestoreOffered()
        onFinish()
    }
}
