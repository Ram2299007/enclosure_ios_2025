import SwiftUI

/// #12 "Restore your chats" after login, like WhatsApp: a screen of its own between login and the
/// home screen (Android: RestoreBackupActivity). It first explains the choice — iCloud, a backup
/// file, or Skip — and only looks in iCloud after the user taps Restore.
/// Shown once per account (ICloudBackup.shouldOfferRestore / markRestoreOffered).
struct RestoreBackupView: View {
    let onFinish: () -> Void

    enum Phase { case intro, searching, found(ICloudBackup.Info), notFound, unavailable(String), restoring, done(String), failed(String) }

    @State private var phase = Phase.intro
    @State private var progress = ""
    @State private var wrong = false
    @State private var confirmSkip = false
    @State private var askPassword = false
    @State private var showImporter = false
    @State private var fileURL: URL?

    private let blue = BackupStyle.blue

    var body: some View {
        VStack(spacing: 16) {
            Spacer().frame(height: 40)
            Image(systemName: icon)
                .font(.system(size: 54, weight: .regular)).foregroundColor(blue)
            Text(title).font(.system(size: 22, weight: .semibold)).foregroundColor(Color("TextColor"))
                .multilineTextAlignment(.center)
            message
            if isWorking { ProgressView().padding(.top, 8) }
            Spacer()
            buttons
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color("background_color").ignoresSafeArea())
        .navigationBarHidden(true)
        .navigationBarBackButtonHidden(true)
        .alert("Skip restoring?", isPresented: $confirmSkip) {
            Button("Skip", role: .destructive) { finish() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("If you skip, your messages and media won't be restored now. You can still restore later in Settings > Chat backup while this phone has no chats.")
        }
        .sheet(isPresented: $askPassword) {
            EnterBackupPasswordSheet(
                title: "Unlock your backup",
                subtitle: fileURL == nil
                    ? "Enter the password you chose when you turned on backup."
                    : "Enter the password you chose when you made this backup file.",
                button: "Restore") { secret in restore(secret) }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data, .item]) { result in
            if case .success(let url) = result {
                fileURL = url
                wrong = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { askPassword = true }
            }
        }
    }

    private var isWorking: Bool {
        switch phase { case .searching, .restoring: return true; default: return false }
    }

    private var icon: String {
        switch phase {
        case .done: return "checkmark.circle"
        case .failed, .unavailable: return "exclamationmark.icloud"
        default: return "icloud.and.arrow.down"
        }
    }

    private var title: String {
        switch phase {
        case .intro: return "Restore your chats"
        case .searching: return "Looking for backups"
        case .found: return "Backup found"
        case .notFound: return "No backup found"
        case .unavailable: return "iCloud not available"
        case .restoring: return "Restoring"
        case .done: return "Restore complete"
        case .failed: return "Restore failed"
        }
    }

    @ViewBuilder private var message: some View {
        switch phase {
        case .intro:
            note("If you backed up Enclosure before, you can bring back your messages and media now.")
            note("Your backup is end-to-end encrypted: you will need its password or your 64-digit recovery code.")
        case .searching:
            note("Searching your iCloud...")
        case .found(let info):
            note("Last backup: \(ChatBackupView.describe(info.date))\nSize: \(ChatBackupView.size(info.size))")
            if wrong {
                Text("That password doesn't open this backup. Try again.")
                    .font(.system(size: 14, weight: .medium)).foregroundColor(.red).multilineTextAlignment(.center)
            }
        case .notFound:
            note("There is no Enclosure backup in your iCloud for this account.\n\nYou can also restore from a backup file, or skip.")
        case .unavailable(let why):
            note(why)
        case .restoring:
            note(progress.isEmpty ? "Restoring your messages and media... keep the app open." : progress)
        case .done(let s):
            note(s)
        case .failed(let s):
            note(s)
            if wrong {
                Text("That password doesn't open this backup file. Try again.")
                    .font(.system(size: 14, weight: .medium)).foregroundColor(.red).multilineTextAlignment(.center)
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        switch phase {
        case .intro:
            BackupPrimaryButton(title: "Restore from iCloud") { search() }
            skipButton
            fileLink
        case .searching, .restoring:
            EmptyView()
        case .found:
            BackupPrimaryButton(title: "Restore") { fileURL = nil; askPassword = true }
            skipButton
        case .notFound:
            BackupPrimaryButton(title: "Restore from a backup file") { showImporter = true }
            skipButton
        case .unavailable, .failed:
            BackupPrimaryButton(title: "Try again") { fileURL == nil ? search() : (askPassword = true) }
            skipButton
            fileLink
        case .done:
            BackupPrimaryButton(title: "Next") { finish() }
        }
    }

    private var skipButton: some View {
        Button { confirmSkip = true } label: {
            Text("Skip").font(.system(size: 16, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(Capsule().fill(Color(red: 0.01, green: 0.17, blue: 0.34)))
                .foregroundColor(.white)
        }
    }

    private var fileLink: some View {
        Button("Restore from a backup file") { showImporter = true }
            .font(.system(size: 15, weight: .medium))
            .foregroundColor(blue)
            .padding(.top, 6)
    }

    private func note(_ s: String) -> some View {
        Text(s).font(.system(size: 15)).foregroundColor(Color("TextColor").opacity(0.8))
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
    }

    private func search() {
        fileURL = nil
        wrong = false
        phase = .searching
        guard ICloudBackup.isSignedIn else {
            phase = .unavailable("Sign in to iCloud in the iPhone Settings (with iCloud Drive on) to restore your backup. You can also restore from a backup file, or skip.")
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

    private func restore(_ secret: String) {
        let cloud: ICloudBackup.Info? = { if case .found(let i) = phase { return i } else { return nil } }()
        let file = fileURL
        wrong = false
        progress = ""
        phase = .restoring
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let r: ChatBackup.Result
                if let url = file {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    r = try ChatBackup.restore(from: url, password: secret)
                } else if let info = cloud {
                    r = try ICloudBackup.restore(info, secret: secret) { p in DispatchQueue.main.async { progress = p } }
                } else {
                    DispatchQueue.main.async { phase = .intro }
                    return
                }
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .inboxUpdated, object: nil, userInfo: ["chatUids": [String]()])
                    phase = .done("Restored \(r.messages) messages and \(r.media) media files.")
                }
            } catch ChatBackup.Failure.wrongPassword {
                DispatchQueue.main.async {
                    wrong = true
                    if let info = cloud { phase = .found(info) } else { phase = .failed("") }
                }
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

/// What the login flow opens instead of the home screen: "Restore your chats" first when this
/// phone has no chats yet, then home (like WhatsApp). Otherwise home straight away.
struct AfterLoginView: View {
    @State private var offerRestore: Bool?

    var body: some View {
        Group {
            switch offerRestore {
            case .none:
                Color("background_color").ignoresSafeArea()
            case .some(true):
                RestoreBackupView { withAnimation(.easeInOut(duration: 0.25)) { offerRestore = false } }
            case .some(false):
                MainActivityOld()
            }
        }
        .onAppear {
            if offerRestore == nil { offerRestore = ICloudBackup.shouldOfferRestore() }
        }
    }
}
