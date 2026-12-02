import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// #12 Chat backup screen (same as Android ChatBackupActivity): one file locked with the user's
/// password; the system Save / Open screens let the user keep it in iCloud Drive (or anywhere).
struct ChatBackupView: View {
    @State private var includeMedia = true
    @State private var busy = false
    @State private var status = ""
    @State private var askBackupPassword = false
    @State private var password1 = ""
    @State private var password2 = ""
    @State private var exportURL: URL?
    @State private var showImporter = false
    @State private var restoreURL: URL?
    @State private var restorePassword = ""
    @State private var askRestorePassword = false
    @State private var recoveryCode: RecoveryCode?
    @State private var pendingExport: URL?
    @State private var codeSaved = false

    struct RecoveryCode: Identifiable { let id = UUID(); let digits: String }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Your messages and media are kept only on this phone. A backup puts them in one file locked with a password you choose. Keep the file in iCloud Drive (pick it on the next screen) to restore it on a new phone.")
                    .font(.system(size: 14)).foregroundColor(Color("TextColor"))
                Text("Nobody can open the backup without your password, not even Enclosure. If you forget it, the backup can't be restored.")
                    .font(.system(size: 14)).foregroundColor(.red)
                Toggle("Include photos, videos and documents", isOn: $includeMedia)
                    .font(.system(size: 14)).padding(.top, 4)
                Button { password1 = ""; password2 = ""; askBackupPassword = true } label: {
                    Text("Back up now").bold().frame(maxWidth: .infinity, minHeight: 48)
                        .background(Capsule().fill(Color(red: 0, green: 0.64, blue: 0.91))).foregroundColor(.white)
                }.disabled(busy).padding(.top, 8)
                Button { showImporter = true } label: {
                    Text("Restore from a backup file").bold().frame(maxWidth: .infinity, minHeight: 48)
                        .background(Capsule().fill(Color(red: 0.01, green: 0.17, blue: 0.34))).foregroundColor(.white)
                }.disabled(busy)
                if busy { ProgressView().frame(maxWidth: .infinity).padding(.top, 8) }
                Text(status).font(.system(size: 14)).foregroundColor(Color("TextColor"))
            }
            .padding(20)
        }
        .background(Color("background_color").ignoresSafeArea())
        .navigationTitle("Chat backup")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $askBackupPassword) { passwordSheet }
        .sheet(item: $recoveryCode, onDismiss: {
            exportURL = pendingExport   // then the system Save screen
            pendingExport = nil
        }) { rc in codeSheet(rc.digits) }
        .sheet(item: $exportURL) { url in
            ExportPicker(url: url) { saved in
                status = saved ? status + " Saved." : "Not saved."
                try? FileManager.default.removeItem(at: url)
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data, .item]) { result in
            if case .success(let url) = result { restoreURL = url; restorePassword = ""; askRestorePassword = true }
        }
        .alert("Enter the backup password", isPresented: $askRestorePassword) {
            SecureField("Password or 64-digit recovery code", text: $restorePassword)
            Button("Restore") { runRestore() }
            Button("Cancel", role: .cancel) { }
        }
    }

    private var passwordSheet: some View {
        NavigationStack {
            Form {
                SecureField("Password (at least \(ChatBackup.minPassword) characters)", text: $password1)
                SecureField("Password again", text: $password2)
                if !password2.isEmpty && password1 != password2 {
                    Text("Passwords don't match").foregroundColor(.red).font(.footnote)
                }
            }
            .navigationTitle("Choose a backup password")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { askBackupPassword = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Continue") { askBackupPassword = false; runBackup(password1) }
                        .disabled(password1.count < ChatBackup.minPassword || password1 != password2)
                }
            }
        }
        .presentationDetents([.medium])
    }

    /// The 64-digit recovery code, shown once: it opens this backup if the password is forgotten.
    private func codeSheet(_ code: String) -> some View {
        let groups = stride(from: 0, to: code.count, by: 4).map { i -> String in
            let a = code.index(code.startIndex, offsetBy: i)
            return String(code[a..<code.index(a, offsetBy: 4)])
        }
        let lines = stride(from: 0, to: groups.count, by: 4).map { groups[$0..<min($0 + 4, groups.count)].joined(separator: "  ") }
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("If you forget your backup password, this code restores your backup. Write it down or keep it in a password manager. Enclosure can't recover it for you.")
                        .font(.system(size: 14))
                    Text(lines.joined(separator: "\n"))
                        .font(.system(size: 17, design: .monospaced))
                        .frame(maxWidth: .infinity)
                        .textSelection(.enabled)
                    Button("Copy") { UIPasteboard.general.string = code }
                        .frame(maxWidth: .infinity)
                    Toggle("I saved my 64-digit recovery code", isOn: $codeSaved)
                        .font(.system(size: 14))
                }
                .padding(20)
            }
            .navigationTitle("Your recovery code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { recoveryCode = nil }.disabled(!codeSaved)
                }
            }
        }
        .interactiveDismissDisabled(true)
    }

    private func runBackup(_ pw: String) {
        busy = true
        status = "Backing up... keep the app open."
        let media = includeMedia
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let (url, r, code) = try ChatBackup.create(password: pw, includeMedia: media)
                DispatchQueue.main.async {
                    busy = false
                    status = "Backup ready: \(r.messages) messages" + (media ? ", \(r.media) media files." : ".")
                    pendingExport = url
                    codeSaved = false
                    recoveryCode = RecoveryCode(digits: code)   // shown once, before saving the file
                }
            } catch {
                DispatchQueue.main.async { busy = false; status = "Backup failed: \(error.localizedDescription)" }
            }
        }
    }

    private func runRestore() {
        guard let url = restoreURL else { return }
        let pw = restorePassword
        restorePassword = ""
        busy = true
        status = "Restoring... keep the app open."
        DispatchQueue.global(qos: .userInitiated).async {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let r = try ChatBackup.restore(from: url, password: pw)
                DispatchQueue.main.async {
                    busy = false
                    status = "Restored \(r.messages) messages and \(r.media) media files."
                    NotificationCenter.default.post(name: .inboxUpdated, object: nil, userInfo: ["chatUids": [String]()])
                }
            } catch {
                DispatchQueue.main.async { busy = false; status = error.localizedDescription }
            }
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
