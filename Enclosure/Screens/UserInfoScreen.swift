//
//  UserInfoScreen.swift
//  Enclosure
//
//  Created by Ram Lohar on 30/04/25.
//

import SwiftUI

struct UserInfoScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) var colorScheme
    
    let recUserId: String
    let recUserName: String
    
    @State private var profile: GetProfileModel?
    @State private var profileImages: [GetUserProfileImagesModel] = []
    @State private var themeColorHex: String = Constant.themeColor
    @State private var mainvectorTintColor: Color = Color(hex: "#01253B")
    
    // ShowImageScreen navigation state
    @State private var navigateToShowImageScreen: Bool = false
    @State private var selectedImageForShow: SelectionBunchModel?
    
    @StateObject private var viewModel = EditProfileViewModel()
    @State private var showSafetyNumber = false
    
    // Computed property for background tint: appThemeColor in light mode, darker tint in dark mode
    private var backgroundTintColor: Color {
        if colorScheme == .light {
            return Color("appThemeColor")
        } else {
            return mainvectorTintColor
        }
    }
    
    // Helper function to hide keyboard
    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
    
    var body: some View {
        ZStack {
            // Background color
            Color("BackgroundColor")
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    hideKeyboard()
                }
            
            VStack(spacing: 0) {
                // Content
                ScrollView {
                    VStack(spacing: 0) {
                        // Profile section
                        profileSection
                        
                        // Name and phone section
                        namePhoneSection
                        
                        // Caption section
                        captionSection

                        // #18f: safety number
                        if !OfficialAccount.is(recUserId) { encryptionSection }
                    }
                }
            }
        }
        .background(
            // Hidden NavigationLink for ShowImageScreen
            NavigationLink(
                destination: Group {
                    if let selectedImage = selectedImageForShow {
                        ShowImageScreen(
                            imageModel: selectedImage,
                            viewHolderTypeKey: nil // Not from chat
                        )
                    } else {
                        EmptyView()
                    }
                },
                isActive: $navigateToShowImageScreen
            ) {
                EmptyView()
            }
            .hidden()
        )
        .sheet(isPresented: $showSafetyNumber) {
            SafetyNumberView(peerUid: recUserId, peerName: recUserName)
        }
        .navigationTitle(recUserName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .background(NavigationGestureEnabler())
        .onAppear {
            print("UserInfoScreen: onAppear - recUserId: \(recUserId), recUserName: \(recUserName)")
            mainvectorTintColor = getMainvectorTintColor(for: themeColorHex)
            loadProfileData()
        }
        .onChange(of: viewModel.list) { newList in
            print("UserInfoScreen: viewModel.list changed, count: \(newList.count)")
            if let firstProfile = newList.first {
                applyProfileData(from: firstProfile)
            }
        }
        .onChange(of: viewModel.listImages) { newImages in
            print("UserInfoScreen: viewModel.listImages changed, count: \(newImages.count)")
            profileImages = newImages
        }
    }
    
    // MARK: - Encryption (#18f)
    private var encryptionSection: some View {
        Button {
            showSafetyNumber = true
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Encryption")
                    .font(.custom("Inter18pt-SemiBold", size: 14))
                    .foregroundColor(Color("TextColor"))
                Text("Messages and media are end-to-end encrypted. Tap to verify.")
                    .font(.custom("Inter18pt-Regular", size: 12))
                    .foregroundColor(Color("TextColor").opacity(0.7))
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 12)
    }

    // MARK: - Profile Section
    private var profileSection: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                // Profile image with theme border
                // Show placeholder if profile is nil, otherwise show actual image
                if profile != nil {
                    ThemeBorderProfileImage(
                        imageURL: profile?.photo,
                        themeColorHex: themeColorHex
                    )
                    .padding(.trailing, 16)
                    .onTapGesture {
                        // Open ShowImageScreen for profile image
                        if let photo = profile?.photo, !photo.isEmpty {
                            selectedImageForShow = SelectionBunchModel(
                                imgUrl: photo,
                                fileName: ""
                            )
                            navigateToShowImageScreen = true
                        }
                    }
                } else {
                    // Show placeholder while loading
                    ThemeBorderProfileImage(
                        imageURL: nil,
                        themeColorHex: themeColorHex
                    )
                    .padding(.trailing, 16)
                }
            }
            .padding(.top, 15)
            
            // Status images RecyclerView (only real photos; none → hidden)
            if !statusImages.isEmpty {
            HStack {
                Spacer()
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 15) {
                        ForEach(statusImages, id: \.id) { imageData in
                            ThemeBorderStatusImage(imageURL: imageData.photo)
                                .onTapGesture {
                                    // Open ShowImageScreen for profile image
                                    selectedImageForShow = SelectionBunchModel(
                                        imgUrl: imageData.photo,
                                        fileName: ""
                                    )
                                    navigateToShowImageScreen = true
                                }
                        }
                    }
                    .padding(.horizontal, 15)
                }
                .fixedSize()
            }
            .padding(.top, 27)
            }
        }
    }

    /// Status photos worth showing: no empty or default ("•••") pictures.
    private var statusImages: [GetUserProfileImagesModel] {
        profileImages.reversed().filter { let p = $0.photo.trimmingCharacters(in: .whitespaces); return !p.isEmpty && !p.hasSuffix("user_profile.png") }
    }
    
    // MARK: - Name and Phone Section
    private var namePhoneSection: some View {
        HStack(alignment: .center, spacing: 20) {
            // Colored bar - 4dp width, use profile's theme color
            Rectangle()
                .fill(Color(hex: themeColorHex))
                .frame(width: 4)
            
            VStack(alignment: .leading, spacing: 3) {
                // Name
                HStack(spacing: 0) {
                    Text((profile?.full_name ?? "Name") + (recUserId == Constant.SenderIdMy ? " (You)" : ""))
                        .font(.custom("Inter18pt-SemiBold", size: 19))
                        .foregroundColor(Color("TextColor"))
                    OfficialBadge(uid: recUserId, size: 20)
                }
                
                // Phone (Enclosure: its Instagram, tap → Instagram)
                if OfficialAccount.is(recUserId) {
                    Button {
                        if let url = OfficialAccount.instagramURL(OfficialAccount.instagram) { UIApplication.shared.open(url) }
                    } label: {
                        Text("@" + OfficialAccount.instagram)
                            .font(.custom("Inter18pt-Medium", size: 15))
                            .foregroundColor(Color(red: 0, green: 0.64, blue: 0.91))
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(profile?.mobile_no ?? "Mobile Number")
                        .font(.custom("Inter18pt-Medium", size: 15))
                        .foregroundColor(Color("gray"))
                }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 20)
        .padding(.top, 50)
        .padding(.bottom, 50)
    }
    
    // MARK: - Caption Section
    private var captionSection: some View {
        VStack {
            Text({ let c = profile?.caption ?? ""; return c.isEmpty ? "\" First Begin To Believe\n Then Believe To Begin \"\n\n- By Founder Enclosure" : c }())
                .font(.custom("Inter18pt-Medium", size: 16))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
                .lineSpacing(10)
                .frame(width: 300)
                .padding(.vertical, 20)
        }
        .frame(maxWidth: .infinity)
        .background(backgroundTintColor)
        .padding(.bottom, 50)
    }
    
    // MARK: - Helper Functions
    private func loadProfileData() {
        // Load profile
        viewModel.fetch_profile_EditProfile(uid: recUserId)
        
        // Load profile images
        viewModel.fetch_user_profile_images_EditProfile(uid: recUserId)
    }
    
    private func applyProfileData(from newProfile: GetProfileModel?) {
        guard let newProfile = newProfile else {
            print("UserInfoScreen: No profile data received")
            return
        }
        print("UserInfoScreen: Profile loaded - \(newProfile.full_name), Photo: \(newProfile.photo)")
        profile = newProfile
        if let newThemeColor = newProfile.themeColor, !newThemeColor.isEmpty {
            themeColorHex = newThemeColor
            mainvectorTintColor = getMainvectorTintColor(for: newThemeColor)
        } else {
            // Use default theme color if not provided
            themeColorHex = Constant.themeColor
            mainvectorTintColor = getMainvectorTintColor(for: Constant.themeColor)
        }
    }
    
    private func getMainvectorTintColor(for themeColor: String) -> Color {
        let colorKey = themeColor.lowercased()
        switch colorKey {
        case "#ff0080": return Color(hex: "#4D0026")
        case "#00a3e9": return Color(hex: "#01253B")
        case "#7adf2a": return Color(hex: "#25430D")
        case "#ec0001": return Color(hex: "#470000")
        case "#16f3ff": return Color(hex: "#05495D")
        case "#ff8a00": return Color(hex: "#663700")
        case "#7f7f7f": return Color(hex: "#2B3137")
        case "#d9b845": return Color(hex: "#413815")
        case "#346667": return Color(hex: "#1F3D3E")
        case "#9846d9": return Color(hex: "#2d1541")
        case "#a81010": return Color(hex: "#430706")
        default: return Color(hex: "#01253B")
        }
    }
}

#Preview {
    UserInfoScreen(
        recUserId: "123",
        recUserName: "John Doe"
    )
}

