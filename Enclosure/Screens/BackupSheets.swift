import SwiftUI
import UIKit

/// #12 Modern sheets for chat backup (Android: BackupSheets.java): how often to back up,
/// create a backup password, enter it (or the 64-digit recovery code) to restore, and the
/// recovery code shown once. Same look in light and dark mode.
enum BackupStyle {
    static let blue = Color(red: 0, green: 0.64, blue: 0.91)
    static let good = Color(red: 0.13, green: 0.64, blue: 0.36)
    static let warn = Color(red: 0.96, green: 0.65, blue: 0.14)
}

/// Icon in a soft circle, title and a short line under it.
struct BackupSheetHeader: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle().fill(BackupStyle.blue.opacity(0.14)).frame(width: 56, height: 56)
                Image(systemName: icon).font(.system(size: 24, weight: .semibold)).foregroundColor(BackupStyle.blue)
            }
            Text(title).font(.system(size: 20, weight: .semibold)).foregroundColor(Color("TextColor"))
                .multilineTextAlignment(.center).padding(.top, 6)
            Text(subtitle).font(.system(size: 14)).foregroundColor(.secondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }
}

struct BackupPrimaryButton: View {
    let title: String
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 16, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(Capsule().fill(BackupStyle.blue))
                .foregroundColor(.white)
                .opacity(enabled ? 1 : 0.45)
        }
        .disabled(!enabled)
    }
}

/// Rounded field with an eye button to show / hide what was typed.
struct BackupSecretField: View {
    let placeholder: String
    @Binding var text: String
    @State private var visible = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack {
            Group {
                if visible {
                    TextField(placeholder, text: $text)
                } else {
                    SecureField(placeholder, text: $text)
                }
            }
            .focused($focused)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled(true)
            .font(.system(size: 16))
            Button { visible.toggle() } label: {
                Image(systemName: visible ? "eye.slash" : "eye").foregroundColor(.secondary)
            }
            .accessibilityLabel(visible ? "Hide password" : "Show password")
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 54)
        .background(RoundedRectangle(cornerRadius: 14).stroke(focused ? BackupStyle.blue : Color.secondary.opacity(0.35),
                                                               lineWidth: focused ? 2 : 1))
    }
}

// MARK: - How often

struct BackupFrequencySheet: View {
    let current: ICloudBackup.Frequency
    let onPick: (ICloudBackup.Frequency) -> Void
    @Environment(\.dismiss) private var dismiss

    private func hint(_ f: ICloudBackup.Frequency) -> String {
        switch f {
        case .daily: return "Every day, recommended"
        case .weekly: return "Once a week"
        case .monthly: return "Once a month"
        case .manual: return "Back up by hand from this screen"
        case .never: return "Your chats are not backed up"
        }
    }

    private var order: [ICloudBackup.Frequency] { [.never, .daily, .weekly, .monthly, .manual] }

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                BackupSheetHeader(icon: "icloud.and.arrow.up", title: "Automatic backup",
                                  subtitle: "Choose how often your chats are backed up to iCloud.")
                    .padding(.bottom, 8)
                ForEach(order) { f in
                    let on = f == current
                    Button {
                        dismiss()
                        onPick(f)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(f.title).font(.system(size: 16, weight: .medium)).foregroundColor(Color("TextColor"))
                                Text(hint(f)).font(.system(size: 13)).foregroundColor(.secondary)
                            }
                            Spacer()
                            ZStack {
                                Circle().stroke(on ? BackupStyle.blue : Color.secondary.opacity(0.4), lineWidth: 2)
                                if on {
                                    Circle().fill(BackupStyle.blue)
                                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundColor(.white)
                                }
                            }
                            .frame(width: 24, height: 24)
                        }
                        .padding(16)
                        .background(RoundedRectangle(cornerRadius: 14).fill(on ? BackupStyle.blue.opacity(0.12) : Color.secondary.opacity(0.07)))
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(on ? BackupStyle.blue : Color.secondary.opacity(0.2), lineWidth: on ? 2 : 1))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(22)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Create a password

struct CreateBackupPasswordSheet: View {
    let title: String
    let subtitle: String
    let button: String
    let onDone: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var p1 = ""
    @State private var p2 = ""

    private var longEnough: Bool { p1.count >= ChatBackup.minPassword }
    private var same: Bool { !p2.isEmpty && p1 == p2 }

    private func rule(_ ok: Bool, _ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle").font(.system(size: 14))
            Text(text).font(.system(size: 13))
        }
        .foregroundColor(ok ? BackupStyle.good : .secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                BackupSheetHeader(icon: "lock.fill", title: title, subtitle: subtitle).padding(.bottom, 6)
                BackupSecretField(placeholder: "New password", text: $p1)
                BackupSecretField(placeholder: "Type it again", text: $p2)
                VStack(spacing: 4) {
                    rule(longEnough, "At least \(ChatBackup.minPassword) characters")
                    rule(same, "Both passwords match")
                }
                .padding(.horizontal, 4)
                Text("Keep this password safe. Enclosure can't reset it for you. You'll also get a 64-digit recovery code as a spare key.")
                    .font(.system(size: 13)).foregroundColor(Color("TextColor"))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 12).fill(BackupStyle.warn.opacity(0.14)))
                BackupPrimaryButton(title: button, enabled: longEnough && same) {
                    let pw = p1
                    dismiss()
                    onDone(pw)
                }
                .padding(.top, 6)
                Button("Cancel") { dismiss() }.foregroundColor(.secondary).padding(.vertical, 6)
            }
            .padding(22)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Enter the password

struct EnterBackupPasswordSheet: View {
    let title: String
    let subtitle: String
    let button: String
    let onDone: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var secret = ""
    @State private var useCode = false

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                BackupSheetHeader(icon: "lock.fill", title: title,
                                  subtitle: useCode
                                  ? "Enter the 64-digit recovery code you saved when you turned on backup. Spaces don't matter."
                                  : subtitle)
                    .padding(.bottom, 6)
                BackupSecretField(placeholder: useCode ? "64-digit recovery code" : "Backup password", text: $secret)
                Button(useCode ? "Use my password instead" : "Forgot password? Use your 64-digit recovery code") {
                    useCode.toggle()
                    secret = ""
                }
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(BackupStyle.blue)
                .frame(maxWidth: .infinity, alignment: .leading)
                BackupPrimaryButton(title: button, enabled: !secret.trimmingCharacters(in: .whitespaces).isEmpty) {
                    let s = useCode ? secret.components(separatedBy: .whitespacesAndNewlines).joined() : secret
                    dismiss()
                    onDone(s)
                }
                .padding(.top, 8)
                Button("Cancel") { dismiss() }.foregroundColor(.secondary).padding(.vertical, 6)
            }
            .padding(22)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Recovery code

struct RecoveryCodeSheet: View {
    let code: String
    let onDone: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var saved = false
    @State private var copied = false

    private var lines: String {
        let groups = stride(from: 0, to: code.count, by: 4).map { i -> String in
            let a = code.index(code.startIndex, offsetBy: i)
            return String(code[a..<code.index(a, offsetBy: min(4, code.count - i))])
        }
        return stride(from: 0, to: groups.count, by: 4)
            .map { groups[$0..<min($0 + 4, groups.count)].joined(separator: "  ") }
            .joined(separator: "\n")
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                BackupSheetHeader(icon: "key.fill", title: "Save your recovery code",
                                  subtitle: "If you forget your backup password, this 64-digit code is the only other way to restore your chats. Enclosure can't recover it for you.")
                Text(lines)
                    .font(.system(size: 17, design: .monospaced))
                    .lineSpacing(6)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity)
                    .padding(16)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.secondary.opacity(0.07)))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.2)))
                Button {
                    UIPasteboard.general.string = code
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy code", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .overlay(Capsule().stroke(BackupStyle.blue, lineWidth: 1.5))
                        .foregroundColor(BackupStyle.blue)
                }
                Toggle("I saved my recovery code", isOn: $saved)
                    .font(.system(size: 15))
                    .tint(BackupStyle.blue)
                BackupPrimaryButton(title: "Done", enabled: saved) {
                    dismiss()
                    onDone()
                }
            }
            .padding(22)
        }
        .interactiveDismissDisabled(true)
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
    }
}
