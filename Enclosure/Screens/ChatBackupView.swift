import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// #12 Chat backup screen, like WhatsApp on iPhone (Android: ChatBackupActivity with Google Drive).
/// Backs up to the app's hidden iCloud folder (ICloudBackup), end-to-end encrypted with the
/// user's backup password + 64-digit recovery code. "Other options" keeps the manual file
/// export / restore that works without iCloud.
struct ChatBackupView: View {
    @State private var busy = false
    @State private var status = ""
    @State private var statusKind = StatusKind.none
    @State private var frequency = ICloudBackup.frequency
    @State private var includeVideos = ICloudBackup.includeVideos
    @State private var hasKey = ICloudBackup.hasKey
    @State private var lastLine = ""
    @State private var cloudInfo: ICloudBackup.Info?

    @State private var passwordMode: PasswordMode?
    @State private var recoveryCode: RecoveryCode?
    @State private var showFrequency = false
    @State private var afterCode: (() -> Void)?
    @State private var askNewCode = false

    @State private var askCloudRestore = false
    @State private var exportURL: URL?
    @State private var pendingExport: URL?
    @State private var showImporter = false
    @State private var restoreURL: URL?
    @State private var restorePassword = ""
    @State private var askRestorePassword = false

    enum StatusKind { case none, working, done, problem }
    enum PasswordMode: String, Identifiable {
        case create, change, export
        var id: String { rawValue }
    }
    struct RecoveryCode: Identifiable { let id = UUID(); let digits: String }

    private let blue = Color(red: 0, green: 0.64, blue: 0.91)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                section("Last backup")
                Text("Back up your messages and media to iCloud. You can restore them when you reinstall Enclosure or sign in on a new iPhone. Your media is not shown in the Files app.")
                    .font(.system(size: 14)).foregroundColor(.secondary)
                    .padding(.bottom, 12)
                Text(lastLine).font(.system(size: 14)).foregroundColor(Color("TextColor"))
                Button { tapBackup() } label: {
                    Text("Back up").font(.system(size: 15, weight: .semibold))
                        .frame(width: 140, height: 40)
                        .background(Capsule().fill(blue)).foregroundColor(.white)
                }
                .disabled(busy)
                .padding(.top, 14)
                if statusKind != .none { statusBox.padding(.top, 14) }

                divider
                section("End-to-end encrypted backup")
                row(title: hasKey ? "End-to-end encrypted backup: On" : "End-to-end encrypted backup",
                    subtitle: hasKey ? "Change backup password" : "Create a backup password") {
                    passwordMode = hasKey ? .change : .create
                }
                if hasKey {
                    row(title: "Create a new 64-digit recovery code",
                        subtitle: "Your current recovery code will stop working for your next backups.") { askNewCode = true }
                }

                divider
                section("iCloud settings")
                row(title: "Back up to iCloud", subtitle: frequency.title) { showFrequency = true }
                Toggle(isOn: $includeVideos) {
                    Text("Include videos").font(.system(size: 15)).foregroundColor(Color("TextColor"))
                }
                .tint(blue)
                .onChange(of: includeVideos) { ICloudBackup.includeVideos = $0 }
                .padding(.vertical, 10)
                row(title: "Restore from iCloud", subtitle: "Bring back messages and media from your iCloud backup") { lookInICloud() }

                divider
                section("Other options")
                row(title: "Export a backup file", subtitle: "Save one file anywhere you like (Files, AirDrop...)") {
                    passwordMode = .export
                }
                row(title: "Restore from a backup file", subtitle: "Also works with a file made on Android") { showImporter = true }
            }
            .padding(20)
        }
        .background(Color("background_color").ignoresSafeArea())
        .navigationTitle("Chat backup")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { refreshLast() }
        .sheet(item: $passwordMode) { mode in passwordSheet(mode) }
        .sheet(isPresented: $showFrequency) {
            BackupFrequencySheet(current: frequency) { f in
                frequency = f
                ICloudBackup.frequency = f
                if f.isAutomatic && !hasKey {
                    // after this sheet has gone
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { passwordMode = .create }
                }
            }
        }
        .sheet(item: $recoveryCode, onDismiss: {
            let next = afterCode
            afterCode = nil
            next?()
        }) { rc in RecoveryCodeSheet(code: rc.digits) { } }
        .sheet(isPresented: $askRestorePassword) {
            EnterBackupPasswordSheet(title: "Unlock your backup",
                                     subtitle: "Enter the password you chose when you made this backup.",
                                     button: "Restore") { pw in restorePassword = pw; runFileRestore() }
        }
        .sheet(isPresented: $askCloudRestore) {
            EnterBackupPasswordSheet(title: "Unlock your backup",
                                     subtitle: cloudInfo.map { "Backup from \(Self.describe($0.date)), \(Self.size($0.size)). Enter the password you chose when you turned on backup." } ?? "Enter the password you chose when you turned on backup.",
                                     button: "Restore") { pw in restorePassword = pw; runCloudRestore() }
        }
        .sheet(item: $exportURL) { url in
            ExportPicker(url: url) { saved in
                setStatus(saved ? "Backup file saved." : "Not saved.", saved ? .done : .problem)
                try? FileManager.default.removeItem(at: url)
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data, .item]) { result in
            if case .success(let url) = result { restoreURL = url; restorePassword = ""; askRestorePassword = true }
        }
        .alert("Create a new recovery code?", isPresented: $askNewCode) {
            Button("Create") { makeNewCode() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Your current recovery code will stop working for your next backups. Create a new one?")
        }
    }

    // MARK: - Pieces

    private func section(_ t: String) -> some View {
        Text(t).font(.system(size: 13, weight: .semibold)).foregroundColor(blue).padding(.bottom, 8)
    }

    private var divider: some View { Divider().padding(.vertical, 16) }

    private func rowLabel(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 15)).foregroundColor(Color("TextColor"))
            Text(subtitle).font(.system(size: 13)).foregroundColor(.secondary).multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private func row(title: String, subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { rowLabel(title: title, subtitle: subtitle) }
            .buttonStyle(.plain)
            .disabled(busy)
    }

    private var statusBox: some View {
        let c: Color = statusKind == .done ? .green : statusKind == .problem ? .red : blue
        return HStack(alignment: .top, spacing: 10) {
            if statusKind == .working { ProgressView().tint(c) }
            Text(status).font(.system(size: 14)).foregroundColor(Color("TextColor"))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(c.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(c.opacity(0.6), lineWidth: 1))
    }

    private func setStatus(_ s: String, _ k: StatusKind) { status = s; statusKind = k; busy = k == .working }

    private func refreshLast() {
        hasKey = ICloudBackup.hasKey
        if let at = ICloudBackup.lastBackupAt {
            let c = ICloudBackup.lastCounts
            lastLine = "iCloud: \(Self.describe(at))\nSize: \(Self.size(ICloudBackup.lastBackupSize)) · \(c.messages) messages, \(c.media) media files"
            if statusKind == .none {
                DispatchQueue.global(qos: .utility).async {
                    guard let p = ICloudBackup.uploadProblem() else { return }
                    DispatchQueue.main.async { if statusKind == .none { setStatus(p, .problem) } }
                }
            }
        } else {
            lastLine = ICloudBackup.isSignedIn ? "iCloud: never" : "iCloud: not signed in. Sign in to iCloud in Settings to back up."
        }
    }

    static func describe(_ d: Date?) -> String {
        guard let d = d else { return "unknown date" }
        let f = DateFormatter()
        f.doesRelativeDateFormatting = true
        f.dateStyle = .medium
        f.timeStyle = .short
        return f.string(from: d)
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    // MARK: - Actions

    private func tapBackup() {
        guard ICloudBackup.isSignedIn else {
            setStatus(ICloudBackup.Failure.notSignedIn.localizedDescription, .problem)
            return
        }
        if !ICloudBackup.hasKey { passwordMode = .create; return }
        runCloudBackup()
    }

    private func runCloudBackup() {
        setStatus("Backing up to iCloud... keep the app open.", .working)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let r = try ICloudBackup.backupNow()
                DispatchQueue.main.async { setStatus("Uploading to iCloud...", .working) }
                let problem = ICloudBackup.uploadProblem(wait: 20)
                DispatchQueue.main.async {
                    refreshLast()
                    if let p = problem { setStatus(p, .problem) }
                    else { setStatus("Backup done: \(r.messages) messages, \(r.media) media files.", .done) }
                }
            } catch {
                DispatchQueue.main.async { setStatus("Backup failed: \(error.localizedDescription)", .problem) }
            }
        }
    }

    private func passwordDone(_ mode: PasswordMode, _ pw: String) {
        switch mode {
        case .create:
            setStatus("Securing your backup...", .working)
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let code = try ICloudBackup.setPassword(pw)
                    DispatchQueue.main.async {
                        hasKey = true
                        ICloudBackup.schedule()
                        setStatus("Backup password set.", .done)
                        showCode(code) { runCloudBackup() }
                    }
                } catch {
                    DispatchQueue.main.async { setStatus("Could not set the password: \(error.localizedDescription)", .problem) }
                }
            }
        case .change:
            setStatus("Securing your backup...", .working)
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try ICloudBackup.changePassword(pw)
                    DispatchQueue.main.async { setStatus("Backup password changed. It is used from your next backup.", .done) }
                } catch {
                    DispatchQueue.main.async { setStatus("Could not set the password: \(error.localizedDescription)", .problem) }
                }
            }
        case .export:
            setStatus("Exporting... keep the app open.", .working)
            let videos = includeVideos
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let (key, header, code) = try ChatBackup.newKey(password: pw)
                    let f = DateFormatter()
                    f.dateFormat = "yyyy-MM-dd"
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent("Enclosure-backup-\(f.string(from: Date())).encbak")
                    let r = try ChatBackup.create(key: key, header: header, includeMedia: true, includeVideos: videos, to: url)
                    DispatchQueue.main.async {
                        setStatus("Backup ready: \(r.messages) messages, \(r.media) media files.", .done)
                        pendingExport = url
                        showCode(code) {
                            exportURL = pendingExport   // then the system Save screen
                            pendingExport = nil
                        }
                    }
                } catch {
                    DispatchQueue.main.async { setStatus("Export failed: \(error.localizedDescription)", .problem) }
                }
            }
        }
    }

    private func showCode(_ code: String, then: @escaping () -> Void) {
        afterCode = then
        recoveryCode = RecoveryCode(digits: code)
    }

    private func makeNewCode() {
        setStatus("Creating a recovery code...", .working)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let code = try ICloudBackup.newRecoveryCode()
                DispatchQueue.main.async {
                    setStatus("New recovery code created. It works for your next backups.", .done)
                    showCode(code) { }
                }
            } catch {
                DispatchQueue.main.async { setStatus("Could not create a code: \(error.localizedDescription)", .problem) }
            }
        }
    }

    private func lookInICloud() {
        setStatus("Searching your iCloud...", .working)
        ICloudBackup.find { result in
            switch result {
            case .success(let info?):
                setStatus("Backup found.", .done)
                cloudInfo = info
                restorePassword = ""
                askCloudRestore = true
            case .success(nil):
                setStatus(ICloudBackup.Failure.notFound.localizedDescription, .problem)
            case .failure(let e):
                setStatus(e.localizedDescription, .problem)
            }
        }
    }

    private func runCloudRestore() {
        guard let info = cloudInfo else { return }
        let pw = restorePassword
        restorePassword = ""
        setStatus("Restoring... keep the app open.", .working)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let r = try ICloudBackup.restore(info, secret: pw) { s in DispatchQueue.main.async { status = s } }
                DispatchQueue.main.async {
                    hasKey = ICloudBackup.hasKey
                    setStatus("Restored \(r.messages) messages and \(r.media) media files.", .done)
                    NotificationCenter.default.post(name: .inboxUpdated, object: nil, userInfo: ["chatUids": [String]()])
                }
            } catch {
                DispatchQueue.main.async { setStatus("Restore failed: \(error.localizedDescription)", .problem) }
            }
        }
    }

    private func runFileRestore() {
        guard let url = restoreURL else { return }
        let pw = restorePassword
        restorePassword = ""
        setStatus("Restoring... keep the app open.", .working)
        DispatchQueue.global(qos: .userInitiated).async {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let r = try ChatBackup.restore(from: url, password: pw)
                DispatchQueue.main.async {
                    setStatus("Restored \(r.messages) messages and \(r.media) media files.", .done)
                    NotificationCenter.default.post(name: .inboxUpdated, object: nil, userInfo: ["chatUids": [String]()])
                }
            } catch {
                DispatchQueue.main.async { setStatus("Restore failed: \(error.localizedDescription)", .problem) }
            }
        }
    }

    // MARK: - Sheets

    private func passwordSheet(_ mode: PasswordMode) -> some View {
        CreateBackupPasswordSheet(
            title: mode == .change ? "Change backup password" : mode == .export ? "Lock this backup file" : "Create a backup password",
            subtitle: mode == .export
                ? "Choose a password for the file. You'll need it to restore from this file."
                : "Your backup is locked with this password. You'll need it to restore your chats.",
            button: mode == .change ? "Change password" : mode == .export ? "Continue" : "Create password"
        ) { pw in
            // let this sheet go before the next one (recovery code) comes up
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { passwordDone(mode, pw) }
        }
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}

/// System "Save to Files" for the backup file.
private struct ExportPicker: UIViewControllerRepresentable {
    let url: URL
    let done: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let p = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        p.delegate = context.coordinator
        return p
    }

    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let done: (Bool) -> Void
        init(done: @escaping (Bool) -> Void) { self.done = done }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { done(true) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { done(false) }
    }
}
