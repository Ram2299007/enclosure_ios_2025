import SwiftUI
import FirebaseCrashlytics

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var showAlert = false
    @State private var alertMessage = ""
    @State private var alertTitle = ""
    // Profile states
    @State private var userProfile: GetProfileModel?
    @State private var navigateToPrivacyPolicy = false
    @State private var navigateToContactUs = false
    @State private var navigateToAccount = false
    @State private var navigateToManageAccount = false
    // Blocked contacts count (loaded from API on appear)
    @State private var blockedCount: Int = 0
    @State private var navigateToBlockedContacts = false
    @State private var navigateToChatBackup = false   // #12
    @State private var myNumber = ""                  // "Your number: ..." (every account has one)
    @State private var numberCheckDue = false         // Telegram-like "Is ... still your number?"
    
    // Helper function to hide keyboard
    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
    
    var body: some View {
        ZStack {
            // Android-style background with dynamic color
            Color("background_color")
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    hideKeyboard()
                }
            
            VStack(spacing: 0) {
                // Settings List
                ScrollView {
                    LazyVStack(spacing: 0) {
                        settingsItemsList
                    }
                    .padding(.top, 20)
                }
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .background(NavigationGestureEnabler())
        .alert(alertTitle, isPresented: $showAlert) {
            Button("OK") { }
        } message: {
            Text(alertMessage)
        }
        .onAppear {
            Crashlytics.crashlytics().log("Settings opened")   // breadcrumb in crash reports
            myNumber = UserDefaults.standard.string(forKey: Constant.PHONE_NUMBERKEY) ?? ""
            numberCheckDue = NumberCheck.isDue
            loadUserProfile()
            loadBlockedCount()
        }
        .navigationDestination(isPresented: $navigateToPrivacyPolicy) {
            PrivacyPolicyView()
        }
        .navigationDestination(isPresented: $navigateToContactUs) {
            ContactUsView()
        }
        .navigationDestination(isPresented: $navigateToAccount) {
            AccountView()
        }
        .navigationDestination(isPresented: $navigateToManageAccount) {
            ManageAccountView(newPhoneNumber: "")
        }
        .navigationDestination(isPresented: $navigateToChatBackup) {
            ChatBackupView()
        }
        .navigationDestination(isPresented: $navigateToBlockedContacts) {
            BlockedContactsView(onCountChanged: { newCount in
                blockedCount = newCount
            })
        }
    }
    
    // MARK: - Settings Items List
    private var settingsItemsList: some View {
        VStack(spacing: 0) {
            if numberCheckDue { numberCheckCard }

            // Blocked contacts — navigates to full list screen
            AndroidSettingsItem(
                icon: "nosign",
                title: "Blocked contacts",
                subtitle: "\(blockedCount)"
            ) {
                navigateToBlockedContacts = true
            }

            // no "Last seen and online" row: Enclosure shows nobody's online / last seen (2026-12-29)
            
            // Account — navigates directly to change number screen
            AndroidSettingsItem(
                icon: "accountsvg",
                title: "Account",
                subtitle: myNumber.isEmpty ? "Add your phone number" : "Your number: \(NumberCheck.pretty(myNumber))"
            ) {
                navigateToAccount = true
            }

            // Contact us
            AndroidSettingsItem(
                icon: "globe",
                title: "Contact us",
                subtitle: "Get in touch !"
            ) {
                handleContactSupport()
            }

            // Privacy Policy
            AndroidSettingsItem(
                icon: "info.circle",
                title: "Privacy Policy",
                subtitle: "Privacy policy"
            ) {
                handlePrivacyPolicy()
            }

            // Live tutorial again: back to the chats, where it starts
            AndroidSettingsItem(
                icon: "play.circle",
                title: "App tutorial",
                subtitle: "Theme, lock and header, step by step"
            ) {
                LiveTutorial.shared.restart()
                dismiss()
            }

            // #12 Chat backup (password-protected file)
            AndroidSettingsItem(
                icon: "icloud.and.arrow.up",
                title: "Chat backup",
                subtitle: "Back up or restore chats with a password"
            ) {
                navigateToChatBackup = true
            }

            // Delete Account — always visible top-level row (Guideline 5.1.1(v))
            AndroidSettingsItem(
                icon: "trash",
                title: "Delete my account",
                subtitle: "Permanently delete your account and data",
                isDestructive: true
            ) {
                handleDeleteAccount()
            }
            
            // Bottom spacing
            Rectangle()
                .frame(height: 100)
                .foregroundColor(Color.clear)
        }
    }
    
    /// Like Telegram, after 30 days away: "Is +91 ... still your number?" No = Change number (same account).
    private var numberCheckCard: some View {
        VStack(spacing: 8) {
            Text("Is \(NumberCheck.pretty(myNumber)) still your number?")
                .font(.custom("Inter18pt-SemiBold", size: 16)).foregroundColor(Color("TextColor"))
                .multilineTextAlignment(.center)
            Text("Keep your number up to date to ensure you can always log into Enclosure.")
                .font(.custom("Inter18pt-Regular", size: 14)).foregroundColor(Color("TextColor").opacity(0.75))
                .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                numberCheckButton("No") {
                    NumberCheck.answered()
                    numberCheckDue = false
                    navigateToAccount = true
                }
                numberCheckButton("Yes") {
                    NumberCheck.answered()
                    withAnimation { numberCheckDue = false }
                }
            }
            .padding(.top, 8)
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color("edittextBg")))
        .padding(.horizontal, 12).padding(.bottom, 10)
    }

    private func numberCheckButton(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.custom("Inter18pt-SemiBold", size: 15)).foregroundColor(.white)
                .frame(maxWidth: .infinity).frame(height: 44)
                .background(Capsule().fill(Color(hex: "#00A3E9")))
        }
        .buttonStyle(.plain)
    }

    // MARK: - API Functions (same as before)
    private func loadUserProfile() {
        ApiService.get_profile(uid: Constant.SenderIdMy) { success, response, message in
            DispatchQueue.main.async {
                if success, let profile = response {
                    userProfile = profile
                    if !NumberCheck.onProfile(profile.mobile_no) { myNumber = profile.mobile_no }
                    // Only save device_type when it matches get_user_active_chat_list format ("1" or "2"), not UUID
                    if !profile.device_type.isEmpty, (profile.device_type == "1" || profile.device_type == "2") {
                        UserDefaults.standard.set(profile.device_type, forKey: Constant.DEVICE_TYPE_KEY)
                    }
                } else {
                    showAlert(title: "Error", message: message)
                }
            }
        }
    }
    
    private func loadBlockedCount() {
        ApiService.getBlockedUsersCount(uid: Constant.SenderIdMy) { count in
            DispatchQueue.main.async {
                blockedCount = count
            }
        }
    }

    private func handleDeleteAccount() {
        navigateToManageAccount = true
    }

    private func handleContactSupport() {
        navigateToContactUs = true
    }
    
    private func handlePrivacyPolicy() {
        navigateToPrivacyPolicy = true
    }
    
    private func showAlert(title: String, message: String) {
        alertTitle = title
        alertMessage = message
        showAlert = true
    }
    
}

// MARK: - Android-style Components

struct AndroidSettingsItem: View {
    let icon: String
    let title: String
    let subtitle: String
    let isDestructive: Bool
    let action: () -> Void
    
    init(icon: String, title: String, subtitle: String, isDestructive: Bool = false, action: @escaping () -> Void) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.isDestructive = isDestructive
        self.action = action
    }
    
    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                // Icon with circular background (Android style)
                ZStack {
                    Circle()
                        .fill(isDestructive ? Color.red.opacity(0.12) : Color("TextColor").opacity(0.1))
                        .frame(width: 40, height: 40)

                    // Check if it's a custom image or system icon
                    if icon.contains("svg") || icon.contains("png") || icon == "accountsvg" {
                        Image(icon)
                            .resizable()
                            .renderingMode(.template)
                            .scaledToFit()
                            .frame(width: 18, height: 18)
                            .foregroundColor(isDestructive ? Color.red : Color("TextColor").opacity(0.6))
                    } else {
                        Image(systemName: icon)
                            .font(.system(size: 18, weight: .medium))
                            .foregroundColor(isDestructive ? Color.red : Color("TextColor").opacity(0.6))
                    }
                }
                
                // Content - Android font styling
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.custom("Inter18pt-Medium", size: 16))
                        .foregroundColor(Color("TextColor"))
                        .fontWeight(.medium)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.custom("Inter18pt-Regular", size: 14))
                            .foregroundColor(Color("TextColor").opacity(0.6))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .buttonStyle(.plain)
    }
}




/// "Last seen and online": kept on the realtime server (InboxClient), the same on every device.
/// Off = nobody sees mine, and I see nobody's.
struct LastSeenSettingsRow: View {
    @State private var show: Bool? = InboxClient.shared.lastSeenShow

    var body: some View {
        HStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(Color("TextColor").opacity(0.1))
                    .frame(width: 40, height: 40)
                Image(systemName: "clock")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundColor(Color("TextColor").opacity(0.6))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("Last seen and online")
                    .font(.custom("Inter18pt-Medium", size: 16))
                    .foregroundColor(Color("TextColor"))
                    .fontWeight(.medium)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(show == false ? "Nobody sees yours, and you do not see other people\u{2019}s"
                                   : "Everyone can see when you are online or were last online")
                    .font(.custom("Inter18pt-Regular", size: 14))
                    .foregroundColor(Color("TextColor").opacity(0.6))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Toggle("", isOn: Binding(
                get: { show ?? true },
                set: { v in
                    show = v
                    InboxClient.shared.lastSeen(v) { show = $0 }
                }
            ))
            .labelsHidden()
            .tint(Color(hex: Constant.themeColor))
            .disabled(show == nil)
            .accessibilityIdentifier("lastSeenToggle")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .onAppear { InboxClient.shared.lastSeen(nil) { show = $0 } }
    }
}

struct SettingsView_Previews: PreviewProvider {
    static var previews: some View {
        SettingsView()
    }
}
