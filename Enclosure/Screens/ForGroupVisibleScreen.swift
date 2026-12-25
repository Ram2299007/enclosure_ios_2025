//
//  ForGroupVisibleScreen.swift
//  Enclosure
//
//  Created by Auto on 2025.
//

import SwiftUI

struct ForGroupVisibleScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) var colorScheme
    
    let group: GroupModel
    
    @State private var groupName: String = ""
    @State private var groupIcon: String = ""
    @State private var members: [GroupMember] = []
    @State private var isLoading: Bool = false
    @State private var showNetworkLoader: Bool = false
    @State private var themeColorHex: String = Constant.themeColor
    @State private var mainvectorTintColor: Color = Color(hex: "#01253B")
    
    // Navigation state
    @State private var navigateToUserInfo: Bool = false
    @State private var navigateToShowImage: Bool = false
    @State private var selectedUserId: String = ""
    @State private var selectedUserName: String = ""
    @State private var selectedImageForShow: SelectionBunchModel?

    // My group (a broadcast list): rename, photo, add / remove members, as Android and Enclosure Web
    @State private var renaming: Bool = false
    @State private var nameDraft: String = ""
    @State private var showPhotoMenu: Bool = false
    @State private var confirmRemovePhoto: Bool = false
    @State private var pickingPhoto: Bool = false
    @State private var addingMembers: Bool = false
    @State private var memberToRemove: GroupMember?
    @State private var busy: Bool = false
    
    // Helper function to hide keyboard
    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
    
    var body: some View {
        ZStack {
            Color("BackgroundColor")
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    hideKeyboard()
                }
            
            VStack(spacing: 0) {
                // Network loader
                if showNetworkLoader {
                    HorizontalProgressBar()
                        .frame(height: 2)
                }
                
                // Content
                ScrollView {
                    VStack(alignment: .trailing, spacing: 0) {
                        // Profile image section (aligned to end/right, matching Android layout_gravity="end")
                        profileImageView
                            .padding(.top, 25)
                            .padding(.trailing, 25)
                        
                        // Group name section with theme bar (matching Android layout_marginStart="20dp", layout_marginTop="60dp")
                        groupNameView
                            .padding(.top, 60)
                            .padding(.leading, 20)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        
                        // Added badge (matching Android layout_marginTop="60dp", layout_marginStart="15dp", layout_marginBottom="20dp")
                        addedBadgeView
                            .padding(.top, 60)
                            .padding(.leading, 15)
                            .padding(.bottom, 20)
                        
                        // Members list (RecyclerView - no extra padding needed)
                        membersListView
                    }
                }
            }
        }
        .navigationTitle("For visible")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .background(NavigationGestureEnabler())
        .onAppear {
            loadGroupDetails()
            setupThemeColor()
        }
        .overlay(renameDialog)
        .confirmationDialog("Group photo", isPresented: $showPhotoMenu, titleVisibility: .visible) {
            if hasPhoto {
                Button("View photo") { openPhoto() }
                Button("Change photo") { pickingPhoto = true }
                Button("Remove photo", role: .destructive) { confirmRemovePhoto = true }
            } else {
                Button("Add photo") { pickingPhoto = true }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Remove group photo?", isPresented: $confirmRemovePhoto) {
            Button("Remove", role: .destructive) { save(name: currentName, icon: nil, removeIcon: true, done: "Group photo removed") }
            Button("Cancel", role: .cancel) {}
        }
        .alert(item: $memberToRemove) { m in
            Alert(
                title: Text("Remove \(displayName(m))?"),
                message: Text("They will no longer get your group messages. Messages already sent stay in their chat with you."),
                primaryButton: .destructive(Text("Remove")) { remove(m) },
                secondaryButton: .cancel()
            )
        }
        .sheet(isPresented: $pickingPhoto) {
            ImagePicker(sourceType: .photoLibrary, selectedImage: Binding(
                get: { nil },
                set: { image in
                    if let image = image {
                        DispatchQueue.main.async { save(name: currentName, icon: image, removeIcon: false, done: "Group photo changed") }
                    }
                }
            ))
        }
        .sheet(isPresented: $addingMembers) {
            GroupAddMembersSheet(memberUids: Set(filteredMembers.compactMap { $0.uid })) { uids in
                add(uids)
            }
        }
        .background(
            // Hidden NavigationLink for UserInfoScreen
            NavigationLink(
                destination: UserInfoScreen(
                    recUserId: selectedUserId,
                    recUserName: selectedUserName
                )
                .onDisappear {
                    navigateToUserInfo = false
                },
                isActive: $navigateToUserInfo
            ) {
                EmptyView()
            }
            .hidden()
        )
        .background(
            // Hidden NavigationLink for ShowImageScreen
            NavigationLink(
                destination: Group {
                    if let imageModel = selectedImageForShow {
                        ShowImageScreen(
                            imageModel: imageModel,
                            viewHolderTypeKey: nil
                        )
                    } else {
                        EmptyView()
                    }
                }
                .onDisappear {
                    navigateToShowImage = false
                },
                isActive: $navigateToShowImage
            ) {
                EmptyView()
            }
            .hidden()
        )
    }
    
    // MARK: - Profile Image View
    private var profileImageView: some View {
        HStack {
            Spacer()
            
            // Profile image with border (clickable to open ShowImageScreen - matching Android)
            Button(action: {
                // my group: View / Change / Remove photo
                showPhotoMenu = true
            }) {
                ZStack {
                    // Border
                    RoundedRectangle(cornerRadius: 360)
                        .stroke(Color("cardBorder"), lineWidth: 2)
                        .frame(width: 111, height: 111)
                    
                    // Profile image
                    CachedAsyncImage(
                        url: URL(string: groupIcon.isEmpty ? "" : groupIcon),
                        content: { image in
                            image
                                .resizable()
                                .scaledToFill()
                        },
                        placeholder: {
                            Image("inviteimg")
                                .resizable()
                                .scaledToFill()
                        }
                    )
                    .frame(width: 107, height: 107)
                    .clipShape(Circle())
                }
            }
            .buttonStyle(PlainButtonStyle())
        }
    }
    
    // MARK: - Group Name View
    private var groupNameView: some View {
        HStack(spacing: 0) {
            // Theme-colored vertical bar
            Rectangle()
                .fill(getThemeBarColor())
                .frame(width: 4)
                .padding(.trailing, 20)
            
            // Group name: tap (or ✎) renames my group
            Button(action: startRename) {
                Text(currentName)
                    .font(.custom("Inter18pt-Medium", size: 19))
                    .fontWeight(.bold)
                    .foregroundColor(Color("TextColor"))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(PlainButtonStyle())
            .accessibilityIdentifier("groupName")

            Button(action: startRename) {
                Text("✎")
                    .font(.system(size: 18))
                    .foregroundColor(Color(hex: "#9EA6B9"))
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())
            .padding(.leading, 6)
            .accessibilityLabel("Rename group")
            .accessibilityIdentifier("renameGroup")

            Spacer(minLength: 20)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    
    // MARK: - Added Badge View
    private var addedBadgeView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(filteredMembers.count == 1 ? "1 member" : "\(filteredMembers.count) members")
                    .font(.custom("Inter18pt-Medium", size: 12))
                    .fontWeight(.bold)
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.black)
                    )
                    .accessibilityIdentifier("memberCount")

                Spacer()
            }

            // my group: add people from my chats
            Button(action: { addingMembers = true }) {
                HStack(spacing: 14) {
                    Text("+")
                        .font(.custom("Inter18pt-Medium", size: 18))
                    Text("Add members")
                        .font(.custom("Inter18pt-Medium", size: 15))
                        .fontWeight(.semibold)
                    Spacer()
                }
                .foregroundColor(Color("TextColor"))
                .padding(.leading, 4)
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())
            .padding(.trailing, 15)
            .accessibilityIdentifier("addMembers")
        }
    }
    
    // MARK: - Members List View
    private var membersListView: some View {
        VStack(spacing: 0) {
            if filteredMembers.isEmpty {
                // Show message if no members (centered)
                if isLoading {
                    HStack {
                        Spacer()
                        ProgressView()
                            .padding()
                        Spacer()
                    }
                } else {
                    HStack {
                        Spacer()
                        Text("No members found")
                            .font(.custom("Inter18pt-Medium", size: 14))
                            .foregroundColor(Color("TextColor"))
                            .padding()
                        Spacer()
                    }
                }
            } else {
                ForEach(filteredMembers) { member in
                    MemberRowView(
                        member: member,
                        onImageTap: {
                            // Open ShowImageScreen
                            if let photo = member.photo, !photo.isEmpty {
                                selectedImageForShow = SelectionBunchModel(
                                    imgUrl: photo,
                                    fileName: ""
                                )
                                navigateToShowImage = true
                            }
                        },
                        onRowTap: {
                            // Navigate to UserInfoScreen
                            if let uid = member.uid, !uid.isEmpty {
                                selectedUserId = uid
                                selectedUserName = member.full_name ?? ""
                                navigateToUserInfo = true
                            }
                        },
                        onRemove: { memberToRemove = member }
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading) // Ensure list aligns left
    }
    
    // MARK: - Filtered Members (excluding current user)
    private var filteredMembers: [GroupMember] {
        let currentUid = Constant.SenderIdMy
        return members.filter { member in
            guard let uid = member.uid else { return false }
            return uid != currentUid
        }
    }
    
    // MARK: - Get Theme Bar Color (matching Android richBox backgroundTintList logic)
    private func getThemeBarColor() -> Color {
        // In light mode, use "#011224" (matching Android else block)
        if colorScheme == .light {
            return Color(hex: "#011224")
        }
        
        // In dark mode, use theme-based darker tint colors (matching Android if block)
        let themeColor = themeColorHex.uppercased() // Android uses uppercase comparison
        
        switch themeColor {
        case "#FF0080":
            return Color(hex: "#4D0026")
        case "#00A3E9":
            return Color(hex: "#01253B")
        case "#7ADF2A":
            return Color(hex: "#25430D")
        case "#EC0001":
            return Color(hex: "#470000")
        case "#16F3FF":
            return Color(hex: "#05495D")
        case "#FF8A00":
            return Color(hex: "#663700")
        case "#7F7F7F":
            return Color(hex: "#2B3137")
        case "#D9B845":
            return Color(hex: "#413815")
        case "#346667":
            return Color(hex: "#1F3D3E")
        case "#9846D9":
            return Color(hex: "#2d1541")
        case "#A81010":
            return Color(hex: "#430706")
        default:
            return Color(hex: "#01253B")
        }
    }
    
    // MARK: - Setup Theme Color (matching Android ThemeColorKey logic)
    private func setupThemeColor() {
        // Get theme color from UserDefaults (matching Android Constant.getSF.getString(Constant.ThemeColorKey, "#00A3E9"))
        // Use Constant.themeColor which should already read from UserDefaults
        themeColorHex = Constant.themeColor
        
        if colorScheme == .dark {
            mainvectorTintColor = getMainvectorTintColor(for: themeColorHex)
        }
    }
    
    // MARK: - Load Group Details
    private func loadGroupDetails() {
        // Set initial values from group model
        groupName = group.name
        groupIcon = group.iconURL
        
        // Fetch group members
        fetchGroupMembers()
    }
    
    // MARK: - My group: rename, photo, add / remove members

    private var currentName: String { groupName.isEmpty ? group.name : groupName }

    /// No photo: the server answers its default picture.
    private var hasPhoto: Bool { !groupIcon.isEmpty && !groupIcon.hasSuffix("user_profile.png") }

    private func openPhoto() {
        selectedImageForShow = SelectionBunchModel(imgUrl: groupIcon, fileName: "")
        navigateToShowImage = true
    }

    private func displayName(_ m: GroupMember) -> String {
        let n = (m.full_name ?? "").trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? (m.mobile_no ?? "this member") : n
    }

    private func startRename() {
        nameDraft = currentName
        renaming = true
    }

    /// iOS 15 has no text field in an alert: a small dialog over the screen.
    @ViewBuilder private var renameDialog: some View {
        if renaming {
            ZStack {
                Color.black.opacity(0.4).ignoresSafeArea().onTapGesture { renaming = false }
                VStack(alignment: .leading, spacing: 16) {
                    Text("Group name")
                        .font(.custom("Inter18pt-Medium", size: 17)).fontWeight(.bold)
                        .foregroundColor(Color("TextColor"))
                    TextField("Group name", text: $nameDraft)
                        .font(.custom("Inter18pt-Medium", size: 16))
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color("edittextBg")))
                        .onChange(of: nameDraft) { v in if v.count > 50 { nameDraft = String(v.prefix(50)) } }
                        .accessibilityIdentifier("groupNameField")
                    HStack {
                        Spacer()
                        Button("Cancel") { renaming = false }
                            .foregroundColor(Color(hex: "#9EA6B9"))
                            .padding(.trailing, 20)
                        Button("Save") {
                            let n = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !n.isEmpty else { Constant.showToast(message: "Missing group name"); return }
                            renaming = false
                            hideKeyboard()
                            if n != currentName { save(name: n, icon: nil, removeIcon: false, done: "Group name changed") }
                        }
                        .font(.custom("Inter18pt-Medium", size: 16).weight(.bold))
                        .foregroundColor(Color(hex: Constant.themeColor))
                        .accessibilityIdentifier("saveGroupName")
                    }
                }
                .padding(22)
                .background(RoundedRectangle(cornerRadius: 16).fill(Color("BackgroundColor")))
                .padding(.horizontal, 30)
            }
        }
    }

    private func save(name: String, icon: UIImage?, removeIcon: Bool, done: String) {
        guard !busy else { return }
        busy = true
        showNetworkLoader = true
        GroupEdit.update(groupId: group.groupId, name: name, icon: icon, removeIcon: removeIcon) { ok, message, data in
            busy = false
            showNetworkLoader = false
            guard ok else { Constant.showToast(message: message); return }
            if let n = data?["group_name"] as? String { groupName = n }
            if let i = data?["group_icon"] as? String { groupIcon = i }
            Constant.showToast(message: done)
            fetchGroupMembers()
        }
    }

    private func add(_ uids: [String]) {
        guard !uids.isEmpty, !busy else { return }
        busy = true
        showNetworkLoader = true
        GroupEdit.addMembers(groupId: group.groupId, uids: uids) { ok, message, data in
            busy = false
            showNetworkLoader = false
            guard ok else { Constant.showToast(message: message); return }
            let n = (data?["added"] as? [Any])?.count ?? uids.count
            // the server skips members and people no longer on Enclosure
            Constant.showToast(message: n == 0 ? "No one was added (already in the group or no longer on Enclosure)"
                               : n == 1 ? "1 member added" : "\(n) members added")
            fetchGroupMembers()
        }
    }

    private func remove(_ m: GroupMember) {
        guard let uid = m.uid, !busy else { return }
        busy = true
        showNetworkLoader = true
        GroupEdit.removeMember(groupId: group.groupId, uid: uid) { ok, message, _ in
            busy = false
            showNetworkLoader = false
            guard ok else { Constant.showToast(message: message); return }
            Constant.showToast(message: "\(displayName(m)) removed")
            fetchGroupMembers()
        }
    }

    // MARK: - Fetch Group Members
    private func fetchGroupMembers() {
        isLoading = true
        showNetworkLoader = true
        
        // Use get_group_details API (matching Android Webservice.get_group_details)
        // Android uses MultipartBody with form data, so we'll use URL-encoded form data
        let urlString = "\(Constant.baseURL)get_group_details"
        guard let url = URL(string: urlString) else {
            print("🚫 [ForGroupVisible] Invalid URL")
            isLoading = false
            showNetworkLoader = false
            return
        }
        
        var request = URLRequest(url: url)
        request.addEnclosureSession()
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        
        // Get viewer_uid (matching Android Constant.getSF.getString(Constant.UID_KEY, ""))
        let viewerUid = Constant.SenderIdMy
        
        // Create form-encoded body (matching Android MultipartBody)
        var components = URLComponents()
        components.queryItems = [
            URLQueryItem(name: "group_id", value: group.groupId),
            URLQueryItem(name: "viewer_uid", value: viewerUid)
        ]
        request.httpBody = components.query?.data(using: .utf8)
        
        URLSession.shared.dataTask(with: request) { data, response, error in
            DispatchQueue.main.async {
                isLoading = false
                showNetworkLoader = false
                
                if let error = error {
                    print("🚫 [ForGroupVisible] Error fetching group members: \(error.localizedDescription)")
                    return
                }
                
                guard let data = data else {
                    print("🚫 [ForGroupVisible] No data received")
                    return
                }
                
                do {
                    // Print raw response for debugging
                    if let rawString = String(data: data, encoding: .utf8) {
                        print("📥 [ForGroupVisible] Raw API response: \(rawString.prefix(500))")
                    }
                    
                    if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        print("📥 [ForGroupVisible] Parsed JSON keys: \(json.keys)")
                        print("📥 [ForGroupVisible] Full JSON: \(json)")
                        
                        // Check error_code first (matching API response structure)
                        if let errorCode = json["error_code"] as? String, errorCode != "200" {
                            print("🚫 [ForGroupVisible] API returned error: \(errorCode)")
                            if let message = json["message"] as? String {
                                print("🚫 [ForGroupVisible] Error message: \(message)")
                            }
                            return
                        }
                        
                        // Response structure: { "data": { "group_name": "...", "group_icon": "...", "themeColor": "...", "members": [...] } }
                        // Matching Android get_group_detailsResponseModel -> groupD -> members
                        if let dataDict = json["data"] as? [String: Any] {
                            print("✅ [ForGroupVisible] Found data dictionary")
                            
                            // Update group name and icon from response (matching Android)
                            if let groupNameFromAPI = dataDict["group_name"] as? String {
                                self.groupName = groupNameFromAPI
                                print("✅ [ForGroupVisible] Updated group name: \(groupNameFromAPI)")
                            }
                            
                            if let groupIconFromAPI = dataDict["group_icon"] as? String {
                                self.groupIcon = groupIconFromAPI
                                print("✅ [ForGroupVisible] Updated group icon: \(groupIconFromAPI)")
                            }
                            
                            // Get themeColor from data level (matching API response)
                            if let themeColorFromAPI = dataDict["themeColor"] as? String {
                                self.themeColorHex = themeColorFromAPI
                                print("✅ [ForGroupVisible] Updated theme color: \(themeColorFromAPI)")
                            }
                            
                            // Get members array from data.members (matching Android data.getMembers())
                            if let membersArray = dataDict["members"] as? [[String: Any]] {
                                print("✅ [ForGroupVisible] Found members array with \(membersArray.count) items")
                                
                                var fetchedMembers: [GroupMember] = []
                                for (index, memberDict) in membersArray.enumerated() {
                                    print("📥 [ForGroupVisible] Parsing member \(index): \(memberDict.keys)")
                                    print("📥 [ForGroupVisible] Member data: \(memberDict)")
                                    
                                    // Create a properly formatted member dictionary for GroupMember
                                    var formattedMember: [String: Any] = [:]
                                    
                                    // Map API fields to GroupMember fields
                                    if let uid = memberDict["uid"] {
                                        formattedMember["uid"] = uid
                                    }
                                    if let fullName = memberDict["full_name"] {
                                        formattedMember["full_name"] = fullName
                                    }
                                    if let mobileNo = memberDict["mobile_no"] {
                                        formattedMember["mobile_no"] = mobileNo
                                    }
                                    if let photo = memberDict["photo"] {
                                        formattedMember["photo"] = photo
                                    }
                                    if let caption = memberDict["caption"] {
                                        formattedMember["caption"] = caption
                                    }
                                    // Use themeColor from data level for all members
                                    formattedMember["themeColor"] = dataDict["themeColor"] ?? self.themeColorHex
                                    
                                    // Try to decode member
                                    do {
                                        let memberData = try JSONSerialization.data(withJSONObject: formattedMember)
                                        let decoder = JSONDecoder()
                                        let member = try decoder.decode(GroupMember.self, from: memberData)
                                        fetchedMembers.append(member)
                                        print("✅ [ForGroupVisible] Successfully parsed member \(index): \(member.full_name ?? "no name"), uid: \(member.uid ?? "no uid")")
                                    } catch {
                                        print("🚫 [ForGroupVisible] Failed to parse member \(index): \(error.localizedDescription)")
                                        print("🚫 [ForGroupVisible] Decoding error details: \(error)")
                                        print("🚫 [ForGroupVisible] Formatted member dict: \(formattedMember)")
                                    }
                                }
                                
                                self.members = fetchedMembers
                                print("✅ [ForGroupVisible] Loaded \(fetchedMembers.count) members out of \(membersArray.count) total")
                                print("✅ [ForGroupVisible] Current user UID: \(Constant.SenderIdMy)")
                                print("✅ [ForGroupVisible] Filtered members count: \(self.filteredMembers.count)")
                            } else {
                                print("⚠️ [ForGroupVisible] No 'members' array found in data dictionary")
                                print("⚠️ [ForGroupVisible] Data keys: \(dataDict.keys)")
                            }
                        } else {
                            print("⚠️ [ForGroupVisible] No 'data' dictionary found in response")
                            print("⚠️ [ForGroupVisible] Response structure: \(json)")
                        }
                    } else {
                        print("🚫 [ForGroupVisible] Failed to parse JSON as dictionary")
                    }
                } catch {
                    print("🚫 [ForGroupVisible] JSON parsing error: \(error.localizedDescription)")
                    if let rawString = String(data: data, encoding: .utf8) {
                        print("🚫 [ForGroupVisible] Raw response: \(rawString)")
                    }
                }
            }
        }.resume()
    }
}

// MARK: - Member Row View
struct MemberRowView: View {
    let member: GroupMember
    let onImageTap: () -> Void
    let onRowTap: () -> Void
    /// My group: a Remove button (nil = none).
    var onRemove: (() -> Void)? = nil
    
    @State private var isPressed: Bool = false
    
    var body: some View {
        // Remove sits beside the row button, not inside it: the row's press gesture took its taps.
        HStack(spacing: 0) {
            row
            if let onRemove = onRemove, member.uid != Constant.SenderIdMy {
                Button(action: onRemove) {
                    Text("Remove")
                        .font(.custom("Inter18pt-Medium", size: 13))
                        .fontWeight(.semibold)
                        .foregroundColor(Color(hex: "#EC0000"))
                        .padding(.horizontal, 10)
                        .frame(height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PlainButtonStyle())
                .accessibilityIdentifier("removeMember")
                .padding(.trailing, 17)
            }
        }
    }

    private var row: some View {
        Button(action: {
            onRowTap()
        }) {
            HStack(spacing: 0) {
                // Profile image with theme border
                Button(action: {
                    onImageTap()
                }) {
                    ZStack {
                        // Border with theme color
                        RoundedRectangle(cornerRadius: 360)
                            .stroke(getThemeBorderColor(), lineWidth: 2)
                            .frame(width: 52, height: 52)
                        
                        // Profile image
                        CachedAsyncImage(
                            url: URL(string: member.photo ?? ""),
                            content: { image in
                                image
                                    .resizable()
                                    .scaledToFill()
                            },
                            placeholder: {
                                Image("inviteimg")
                                    .resizable()
                                    .scaledToFill()
                            }
                        )
                        .frame(width: 48, height: 48)
                        .clipShape(Circle())
                    }
                }
                .buttonStyle(PlainButtonStyle())
                .padding(.leading, 18)
                .padding(.trailing, 20)
                
                // Name and caption
                VStack(alignment: .leading, spacing: 0) {
                    // Name (truncated to 20 chars)
                    Text(getDisplayName())
                        .font(.custom("Inter18pt-Bold", size: 16))
                        .fontWeight(.bold)
                        .foregroundColor(Color("TextColor"))
                        .lineLimit(1)
                    
                    // Caption (truncated to 35 chars)
                    Text(getDisplayCaption())
                        .font(.custom("Inter18pt-Medium", size: 12))
                        .fontWeight(.medium)
                        .foregroundColor(Color(hex: "#9EA6B9"))
                        .lineLimit(1)
                        .padding(.top, 0)
                }
                
                Spacer()

            }
            .padding(.vertical, 10)
            .padding(.horizontal, 17)
            .background(
                isPressed ? Color("customRipple") : Color.clear
            )
        }
        .buttonStyle(PlainButtonStyle())
        .onLongPressGesture(minimumDuration: 0, maximumDistance: .infinity, pressing: { pressing in
            withAnimation(.easeInOut(duration: 0.1)) {
                isPressed = pressing
            }
        }, perform: {})
    }
    
    // MARK: - Get Display Name
    private func getDisplayName() -> String {
        let currentUid = Constant.SenderIdMy
        let name: String
        
        if let uid = member.uid, uid == currentUid {
            // Show current user's name with "(You)"
            let userName = UserDefaults.standard.string(forKey: Constant.full_name) ?? ""
            name = userName.isEmpty ? (member.full_name ?? "") : userName
            return name + " (You)"
        } else {
            name = member.full_name ?? ""
        }
        
        // Truncate to 20 chars
        if name.count > 20 {
            return String(name.prefix(20)) + "..."
        }
        return name
    }
    
    // MARK: - Get Display Caption
    private func getDisplayCaption() -> String {
        let caption = member.caption ?? ""
        
        // Truncate to 35 chars
        if caption.count > 35 {
            return String(caption.prefix(35)) + "..."
        }
        return caption
    }
    
    // MARK: - Get Theme Border Color
    private func getThemeBorderColor() -> Color {
        guard let themeColor = member.themeColor, !themeColor.isEmpty else {
            return Color(hex: Constant.themeColor)
        }
        return Color(hex: themeColor)
    }
}

// MARK: - Helper Function
private func getMainvectorTintColor(for themeColor: String) -> Color {
    // Return darker tint color based on theme (matching Android logic)
    return Color(hex: "#01253B")
}

// MARK: - Add members (people from my chats who are not in the group yet)
struct GroupAddMembersSheet: View {
    @Environment(\.dismiss) private var dismiss
    let memberUids: Set<String>
    let onAdd: ([String]) -> Void

    @State private var people: [UserActiveContactModel] = []
    @State private var picked: Set<String> = []
    @State private var loading = true

    var body: some View {
        NavigationView {
            Group {
                if loading && people.isEmpty {
                    ProgressView()
                } else if people.isEmpty {
                    Text("Everyone in your chats is already in this group")
                        .font(.custom("Inter18pt-Medium", size: 14))
                        .foregroundColor(Color(hex: "#9EA6B9"))
                        .multilineTextAlignment(.center)
                        .padding()
                } else {
                    List(people, id: \.uid) { p in
                        Button(action: {
                            if picked.contains(p.uid) { picked.remove(p.uid) } else { picked.insert(p.uid) }
                        }) {
                            HStack(spacing: 14) {
                                CachedAsyncImage(
                                    url: URL(string: p.photo),
                                    content: { $0.resizable().scaledToFill() },
                                    placeholder: { Image("inviteimg").resizable().scaledToFill() }
                                )
                                .frame(width: 40, height: 40)
                                .clipShape(Circle())
                                Text(p.fullName.isEmpty ? p.mobileNo : p.fullName)
                                    .font(.custom("Inter18pt-Medium", size: 16))
                                    .foregroundColor(Color("TextColor"))
                                Spacer()
                                Image(systemName: picked.contains(p.uid) ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(picked.contains(p.uid) ? Color(hex: Constant.themeColor) : Color(hex: "#9EA6B9"))
                                    .font(.system(size: 22))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PlainButtonStyle())
                        .accessibilityIdentifier("pick_\(p.uid)")
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("Add members")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(picked.isEmpty ? "Add" : "Add (\(picked.count))") {
                        let uids = people.map { $0.uid }.filter { picked.contains($0) }
                        dismiss()
                        onAdd(uids)
                    }
                    .disabled(picked.isEmpty)
                    .accessibilityIdentifier("confirmAddMembers")
                }
            }
        }
        .onAppear(perform: load)
    }

    private func usable(_ list: [UserActiveContactModel]) -> [UserActiveContactModel] {
        let me = Constant.SenderIdMy
        var seen = Set<String>()
        return list.filter { c in
            !c.uid.isEmpty && c.uid != me && !OfficialAccount.is(c.uid) && !c.block
                && !memberUids.contains(c.uid) && seen.insert(c.uid).inserted
        }
    }

    private func load() {
        ChatCacheManager.shared.fetchChats { cached in
            if people.isEmpty { people = usable(cached) }
        }
        ApiService.get_user_active_chat_list(uid: Constant.SenderIdMy) { success, _, data, _ in
            DispatchQueue.main.async {
                loading = false
                if success, let data = data { people = usable(data) }
            }
        }
    }
}
