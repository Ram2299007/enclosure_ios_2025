//
//  videoCallView.swift
//  Enclosure
//
//  Created by Ram Lohar on 30/04/25.
//

import Foundation
import SwiftUI
import AVFoundation

struct videoCallView: View {
    @StateObject private var viewModel = CallViewModel()
    @StateObject private var callLogViewModel = CallLogViewModel(logType: .video)
    @State private var dragOffset: CGSize = .zero
    @State private var isStretchedUp = false
    @State private var isButtonVisible = false
    @Binding var isMainContentVisible: Bool
    @Binding var isTopHeaderVisible: Bool
    @State private var isPressed = false
    
    // Dynamic theme color for UI elements
    private var themeColor: Color {
        Color(hex: Constant.themeColor)
    }
    
    // Long press dialog state - use @Binding to connect to parent
    @Binding var selectedCallLogForDialog: CallLogUserInfo?
    @Binding var callDialogPosition: CGPoint
    @Binding var showCallLogDialog: Bool
    
    // Clear log dialog state
    @Binding var showClearVideoCallLogDialog: Bool
    
    // Tab state
    @State private var selectedTab: VideoCallTab = .log
    @State private var isSearchVisible = false
    @State private var searchText = ""
    @FocusState private var isSearchFieldFocused: Bool
    @State private var isBackLayoutVisible = false
    @State private var isContactLayoutVisible = false
    @State private var isBottomCallerVisible = false
    @State private var isShowingCallHistory = false
    @State private var selectedHistoryContact: CallLogUserInfo?
    @State private var selectedHistoryEntries: [CallHistoryEntry] = []
    @State private var selectedHistoryDateLabel: String = ""
    @State private var wasBackLayoutVisibleBeforeHistory = false
    @State private var wasTopHeaderVisibleBeforeHistory = false
    @State private var activeVideoCallPayload: VideoCallPayload?
    @State private var isScrollEnabled = false
    @State private var showBlockUserSheet = false

    enum VideoCallTab {
        case log, contact
    }

    private var trimmedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredContacts: [CallingContactModel] {
        let contacts = viewModel.contactList.filter { $0.uid != Constant.SenderIdMy }
        
        guard !trimmedSearchText.isEmpty else { return contacts }

        return contacts.filter { contact in
            contact.fullName.lowercased().contains(trimmedSearchText.lowercased()) ||
            contact.mobileNo.contains(trimmedSearchText)
        }
    }

    var body: some View {
        ZStack {
            Color("background_color")
                .ignoresSafeArea()
            
            VStack(spacing: 0) {
                // Back arrow layout (backlyt): height follows full screen (Android applyBackRows)
                Group {
                    HStack(spacing: 0) {
                        // Back arrow button
                        backArrowButton()
                            .padding(.leading, 20)
                            .padding(.trailing, 5)

                        // Same as Android: the search field opens here, right of "<" (blue bar,
                        // "Search Name or Number"); Last / A-Z / menu stay in their row below.
                        if isSearchVisible {
                            HStack(spacing: 0) {
                                Rectangle()
                                    .fill(Color(hex: Constant.themeColor))
                                    .frame(width: 1, height: 19.24)
                                TextField("Search Name or Number", text: $searchText)
                                    .font(.custom("Inter18pt-Medium", size: 15))
                                    .foregroundColor(Color("TextColor"))
                                    .focused($isSearchFieldFocused)
                                    .textInputAutocapitalization(.never)
                                    .disableAutocorrection(true)
                                    .padding(.leading, 13)
                                if !searchText.isEmpty {
                                    Button(action: { searchText = "" }) {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundColor(Color("gray3"))
                                            .font(.system(size: 16))
                                    }
                                    .padding(.horizontal, 4)
                                }
                            }
                            .padding(.leading, 8)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                        } else {
                            Spacer()
                        }

                        // The search icon stays at the right and opens / closes the field.
                        if selectedTab == .contact && !isShowingCallHistory {
                            searchIconButton()
                        }
                    }
                    .frame(height: 50)
                    .padding(.top, 10)
                    .fullScreenRow(visible: isBackLayoutVisible)
                }
                
                if isShowingCallHistory, let selectedHistoryContact {
                    CallHistoryHeaderView(
                        contact: selectedHistoryContact,
                        dateLabel: selectedHistoryDateLabel
                    )
                    .padding(.top, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                // Header open, A-Z: the search icon in its own row above Last / A-Z, on the right
                // (Android's searchData row). In full screen it moves into the "<" row above.
                HStack(spacing: 0) {
                    Spacer()
                    searchIconButton()
                }
                .padding(.top, 10)
                .fullScreenRow(visible: !isBackLayoutVisible && selectedTab == .contact && !isSearchVisible && !isShowingCallHistory)

                // ── Single toolbar row (mirrors inviteScreen.swift search pattern)
                if !isShowingCallHistory {
                    HStack(spacing: 0) {

                        Group {
                            // [Last]  [A-Z]  [Spacer]  [⋮] (search lives in the row above, like Android)
                            Button(action: { handleLogTabClick() }) {
                                Text("Last")
                                    .font(.custom("Inter18pt-Medium", size: 12))
                                    .fontWeight(.bold)
                                    .foregroundColor(selectedTab == .log ? .white : .black)
                                    .frame(width: 70, height: 30)
                                    .background(selectedTab == .log ? Color("buttonColorTheme") : Color("gray2"))
                                    .cornerRadius(20)
                            }

                            Button(action: { handleContactTabClick() }) {
                                Text("A - Z")
                                    .font(.custom("Inter18pt-Medium", size: 12))
                                    .fontWeight(.bold)
                                    .foregroundColor(selectedTab == .contact ? .white : .black)
                                    .frame(width: 70, height: 30)
                                    .background(selectedTab == .contact ? Color("buttonColorTheme") : Color("gray2"))
                                    .cornerRadius(20)
                            }
                            .padding(.leading, 15)

                            Spacer()

                        }

                        // 3-dot menu — always in this row (Android: menu next to Last / A-Z)
                        Menu {
                            Button(action: { showClearVideoCallLogDialog = true }) {
                                Label("Clear Log", systemImage: "trash")
                            }
                            Button(action: { showBlockUserSheet = true }) {
                                Label("Block User", systemImage: "person.fill.xmark")
                            }
                        } label: {
                            VStack(spacing: 3) {
                                Circle()
                                    .fill(Color("menuPointColor"))
                                    .frame(width: 4, height: 4)
                                Circle()
                                    .fill(themeColor)
                                    .frame(width: 4, height: 4)
                                Circle()
                                    .fill(Color(red: 0x9E/255, green: 0xA6/255, blue: 0xB9/255))
                                    .frame(width: 4, height: 4)
                            }
                            .frame(width: 36, height: 36)
                            .background(.ultraThinMaterial, in: Circle())
                        }
                        .frame(width: 40, height: 40)
                        .padding(.trailing, 10)
                    }
                    .padding(.leading, 20)
                    .padding(.top, 15)
                    .animation(.easeInOut(duration: 0.2), value: isSearchVisible)
                }
                
                // Content area - RecyclerViews
                ZStack {
                    if isShowingCallHistory {
                        if selectedHistoryEntries.isEmpty {
                            logEmptyStateView(text: "No detailed history yet")
                        } else {
                            ScrollView {
                                VStack(spacing: 0) {
                                CallHistoryListView(
                                    entries: selectedHistoryEntries,
                                    logType: .video,
                                    themeHex: Constant.themeColor // Use global theme color for all users
                                )
                                .padding(.top, 4)
                                }
                                .fullScreenPullDownProbe()
                            }
                            .scrollDisabled(!isScrollEnabled)
                            .fullScreenPullDown(enabled: isScrollEnabled) { handleSwipeDown() }
                            .simultaneousGesture(
                                DragGesture()
                                    .onChanged { value in
                                        _ = value   // no per-frame state: it re-rendered the whole tab while dragging
                                    }
                                    .onEnded { value in
                                        if !isScrollEnabled {
                                            withAnimation(.easeInOut(duration: 0.30)) {
                                                if value.translation.height < -50 && abs(value.translation.height) > 2 * abs(value.translation.width) {
                                                    isStretchedUp = true
                                                    isMainContentVisible = false
                                                    isBackLayoutVisible = true
                                                    isButtonVisible = true
                                                    isScrollEnabled = true
                                                    isTopHeaderVisible = true
                                                } else if value.translation.height > 50 && abs(value.translation.height) > 2 * abs(value.translation.width) {
                                                    handleSwipeDown()
                                                }
                                                dragOffset = .zero
                                            }
                                        }
                                    }
                            )
                            .animation(.spring(), value: dragOffset)
                            .transition(.opacity)
                        }
                    }
                    // Log RecyclerView (recyclerviewLast)
                    else if selectedTab == .log {
                        ZStack {
                            if callLogViewModel.isLoading && !callLogViewModel.hasCachedSections {
                                ZStack {
                                    Color("background_color")
                                        .ignoresSafeArea()
                                    HorizontalProgressBar()
                                        .frame(width: 40, height: 2)
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else if let errorMessage = callLogViewModel.errorMessage,
                                      !errorMessage.isEmpty,
                                      callLogViewModel.sections.isEmpty {
                                logEmptyStateView(text: errorMessage)
                            } else if callLogViewModel.sections.isEmpty {
                                callHistoryEmptyStateView()
                            } else {
                                ScrollView {
                                    VStack(spacing: 0) {
                                    CallLogListView(
                                        sections: callLogViewModel.sections,
                                        logType: .video,
                                        onEntrySelected: handleCallHistorySelection,
                                        onLongPress: { callLog, position in
                                            selectedCallLogForDialog = callLog
                                            callDialogPosition = position
                                            showCallLogDialog = true
                                        }
                                    )
                                    }
                                    .fullScreenPullDownProbe()
                                }
                                .scrollDisabled(!isScrollEnabled)
                                .fullScreenPullDown(enabled: isScrollEnabled) { handleSwipeDown() }
                                .simultaneousGesture(
                                    DragGesture()
                                        .onChanged { value in
                                            _ = value   // no per-frame state: it re-rendered the whole tab while dragging
                                        }
                                        .onEnded { value in
                                            if !isScrollEnabled {
                                                withAnimation(.easeInOut(duration: 0.30)) {
                                                    if value.translation.height < -50 && abs(value.translation.height) > 2 * abs(value.translation.width) {
                                                        isStretchedUp = true
                                                        isMainContentVisible = false
                                                        isBackLayoutVisible = true
                                                        isButtonVisible = true
                                                        isScrollEnabled = true
                                                        isTopHeaderVisible = true
                                                    } else if value.translation.height > 50 && abs(value.translation.height) > 2 * abs(value.translation.width) {
                                                        handleSwipeDown()
                                                    }
                                                    dragOffset = .zero
                                                }
                                            }
                                        }
                                )
                                .animation(.spring(), value: dragOffset)
                                .transition(.opacity)
                            }
                        }
                        .transition(.opacity)
                    }
                    
                    // Contact RecyclerView (recyclerviewAZ)
                    if selectedTab == .contact {
                        ZStack {
                            if viewModel.isLoading && !viewModel.hasCachedContacts {
                                // Progress bar - matching Android
                                ProgressView()
                                    .progressViewStyle(LinearProgressViewStyle(tint: Color("TextColor")))
                                    .frame(width: 40, height: 2)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else if filteredContacts.isEmpty {
                                if viewModel.contactList.isEmpty {
                                    let _ = print("📹 [videoCallView] Showing empty state - contactList count: \(viewModel.contactList.count), isLoading: \(viewModel.isLoading)")
                                    // Empty state card - matching Android noData card
                                    HStack(spacing: 0) {
                                        Text("Press")
                                            .font(.custom("Inter18pt-Medium", size: 14))
                                            .foregroundColor(Color("TextColor"))
                                        Text("  A - Z  ")
                                            .font(.custom("Inter18pt-Medium", size: 14))
                                            .foregroundColor(Color("TextColor"))
                                        Text("for contact")
                                            .font(.custom("Inter18pt-Medium", size: 14))
                                            .foregroundColor(Color("TextColor"))
                                    }
                                    .padding(12)
                                    .background(Color("cardBackgroundColornew"))
                                    .cornerRadius(20)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .allowsHitTesting(false)
                                } else {
                                    Text("No contacts found")
                                        .font(.custom("Inter18pt-Medium", size: 14))
                                        .foregroundColor(Color("TextColor"))
                                        .padding(12)
                                        .background(Color("cardBackgroundColornew"))
                                        .cornerRadius(20)
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                        .allowsHitTesting(false)
                                }
                            } else {
                                let _ = print("📹 [videoCallView] Showing contact list - contactList count: \(filteredContacts.count)")
                                // Contact list
                                ScrollView {
                                    VStack(spacing: 0) {
                                    VStack(spacing: 0) {
                                        ForEach(filteredContacts, id: \.uid) { contact in
                                            VideoCallingContactRowView(contact: contact) { selectedContact in
                                                startVideoCall(for: selectedContact)
                                            }
                                        }
                                    }
                                    }
                                    .fullScreenPullDownProbe()
                                }
                                .scrollDisabled(!isScrollEnabled)
                                .fullScreenPullDown(enabled: isScrollEnabled) { handleSwipeDown() }
                                .simultaneousGesture(
                                    DragGesture()
                                        .onChanged { value in
                                            _ = value   // no per-frame state: it re-rendered the whole tab while dragging
                                        }
                                        .onEnded { value in
                                            if !isScrollEnabled {
                                                withAnimation(.easeInOut(duration: 0.30)) {
                                                    if value.translation.height < -50 && abs(value.translation.height) > 2 * abs(value.translation.width) {
                                                        isStretchedUp = true
                                                        isMainContentVisible = false
                                                        isBackLayoutVisible = true
                                                        isButtonVisible = true
                                                        isScrollEnabled = true
                                                        isTopHeaderVisible = true
                                                    } else if value.translation.height > 50 && abs(value.translation.height) > 2 * abs(value.translation.width) {
                                                        handleSwipeDown()
                                                    }
                                                    dragOffset = .zero
                                                }
                                            }
                                        }
                                )
                                .animation(.spring(), value: dragOffset)
                                .transition(.opacity)
                            }
                        }
                        .transition(.opacity)
                    }
                }
                .padding(.top, 5) // 5dp spacing between tabs and list view
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                
                // Bottom caller section (bottomcaller2) - initially hidden
                if isBottomCallerVisible {
                    HStack(spacing: 0) {
                        // Contact info and video call button will go here
                        Text("Bottom Caller Section")
                            .font(.custom("Inter18pt-Medium", size: 16))
                            .foregroundColor(.white)
                            .padding()
                    }
                    .frame(height: 78)
                    .frame(maxWidth: .infinity)
                    .background(Color("dxPatti"))
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .padding(.top, 15)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .gesture(
            DragGesture()
                .onChanged { value in
                    _ = value   // no per-frame state: it re-rendered the whole tab while dragging
                }
                .onEnded { value in
                    withAnimation(.easeInOut(duration: 0.30)) {
                        if value.translation.height < -50 && abs(value.translation.height) > 2 * abs(value.translation.width) {
                            isStretchedUp = true
                            isMainContentVisible = false
                            isBackLayoutVisible = true
                            isButtonVisible = true
                            isScrollEnabled = true
                            isTopHeaderVisible = true
                        } else if value.translation.height > 50 && abs(value.translation.height) > 2 * abs(value.translation.width) {
                            handleSwipeDown()
                        }
                        dragOffset = .zero
                    }
                }
        )
        .animation(.spring(), value: dragOffset)
        .overlay(
            // Back button overlay when stretched up
            Group {
                if isButtonVisible && !isBackLayoutVisible {
                    backArrowButton()
                        .padding(.leading, 20)
                        .padding(.bottom, 30)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .transition(.opacity)
                }
            },
            alignment: .bottomLeading
        )
        .onAppear {
            isTopHeaderVisible = false
            callLogViewModel.fetchCallLogs(uid: Constant.SenderIdMy, force: true)
            viewModel.fetchContactList(uid: Constant.SenderIdMy)
        }
        .onChange(of: isSearchVisible) { isVisible in
            if isVisible {
                DispatchQueue.main.async {
                    isSearchFieldFocused = true
                }
            } else {
                hideKeyboard()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("IncomingCallCancelled"))) { notification in
            let roomId = (notification.userInfo as? [String: String])?["roomId"] ?? ""
            NSLog("📞 [videoCallView] IncomingCallCancelled received - dismissing video UI. roomId=\(roomId)")
            print("📞 [videoCallView] IncomingCallCancelled received - dismissing video UI. roomId=\(roomId)")
            activeVideoCallPayload = nil
        }
        .fullScreenCover(item: $activeVideoCallPayload) { payload in
            VideoCallScreen(payload: payload)
                .onDisappear {
                    if !ActiveCallManager.shared.isInPiPMode {
                        activeVideoCallPayload = nil
                    }
                }
        }
        .sheet(isPresented: $showBlockUserSheet) {
            BlockUserSelectionView(
                contacts: uniqueBlockableContacts,
                isPresented: $showBlockUserSheet
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    // Merged & deduplicated contacts from video call log + A-Z list (excluding self), sorted A-Z
    private var uniqueBlockableContacts: [BlockableContact] {
        var seen = Set<String>()
        var result: [BlockableContact] = []

        // 1. Video call log entries (Last tab)
        for section in callLogViewModel.sections {
            for entry in section.userInfo {
                let fid = entry.friendId
                if !fid.isEmpty && fid != Constant.SenderIdMy && !seen.contains(fid) {
                    seen.insert(fid)
                    result.append(BlockableContact(entry))
                }
            }
        }

        // 2. A-Z contacts (adds anyone not already in the log)
        for contact in viewModel.contactList {
            if !contact.uid.isEmpty && contact.uid != Constant.SenderIdMy && !seen.contains(contact.uid) {
                seen.insert(contact.uid)
                result.append(BlockableContact(contact))
            }
        }

        // Sort alphabetically so the sheet feels like an address book
        return result.sorted { $0.fullName.lowercased() < $1.fullName.lowercased() }
    }
}

extension videoCallView {
    private func hideKeyboard() {
        isSearchFieldFocused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func handleBackArrowTap() {
        if isSearchVisible {
            isSearchVisible = false
            searchText = ""
            hideKeyboard()
        }

        if isShowingCallHistory {
            clearHistorySelection()
            return
        }
        
        withAnimation {
            isPressed = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            isPressed = false
            handleSwipeDown()
        }
    }
    
    private func handleSwipeDown() {
        if isShowingCallHistory {
            clearHistorySelection(animated: false)
        }
        
        // One animation for the header, the "<" row and the list (Android: one animator). The
        // row used to be removed 0.1s later outside any animation, so it was cut off mid-motion.
        withAnimation(.easeInOut(duration: 0.30)) {
            isStretchedUp = false
            isMainContentVisible = true
            isTopHeaderVisible = false
            isBackLayoutVisible = false
            isButtonVisible = false
            isScrollEnabled = false
        }
        isPressed = false
    }
    
    /// Search icon (A-Z): opens the search field in the Last / A-Z row.
    private func searchIconButton() -> some View {
        Button(action: {
            if isSearchVisible {
                // Close: field and keyboard away, filter cleared; the list stays full screen.
                withAnimation(.easeInOut(duration: 0.2)) {
                    isSearchVisible = false
                    searchText = ""
                }
                hideKeyboard()
                return
            }
            // Open: full screen (one 0.30s animation) with the field beside "<", keyboard up.
            withAnimation(.easeInOut(duration: 0.30)) {
                isSearchVisible = true
                isStretchedUp = true
                isMainContentVisible = false
                isTopHeaderVisible = true
                isBackLayoutVisible = true
                isButtonVisible = true
                isScrollEnabled = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                isSearchFieldFocused = true
            }
        }) {
            Image("search")
                .resizable()
                .scaledToFit()
                .frame(width: 20, height: 20)
                .frame(width: 40, height: 40)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .padding(.trailing, 10)
    }

    private func backArrowButton() -> some View {
        Button(action: handleBackArrowTap) {
            ZStack {
                if isPressed {
                    Circle()
                        .fill(Color.gray.opacity(0.3))
                        .frame(width: 40, height: 40)
                        .scaleEffect(isPressed ? 1.2 : 1.0)
                        .animation(.easeOut(duration: 0.3), value: isPressed)
                }
                
                Image("leftvector")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 25, height: 18)
                    .foregroundColor(Color("icontintGlobal"))
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onEnded { _ in
                    withAnimation {
                        isPressed = false
                    }
                }
        )
        .buttonStyle(.plain)
    }
}

// Placeholder views for video call log and contact rows
// Video call contact row view matching Android get_calling_contact_list_row.xml
struct VideoCallingContactRowView: View {
    let contact: CallingContactModel
    var onCallTapped: ((CallingContactModel) -> Void)? = nil
    @State private var isExpanded = false
    @State private var callButtonWidth: CGFloat = 0
    
    // Dynamic theme color for UI elements - use global theme for all users
    private var themeColor: Color {
        Color(hex: Constant.themeColor)
    }
    
    // Truncate name to 22 characters like Android
    private var displayName: String {
        if contact.fullName.count > 22 {
            return String(contact.fullName.prefix(22)) + "..."
        }
        return contact.fullName
    }
    
    var body: some View {
        HStack(spacing: 0) {
            // Main content area - matching Android call1 LinearLayout with marginTop="10dp" and marginBottom="10dp"
            HStack(spacing: 0) {
                // Profile image with theme border - matching chatView CardView design
                // Android: marginLeft="20dp", marginRight="20dp" on themeBorder FrameLayout
                CallingContactCardView(image: contact.photo, themeColor: contact.themeColor)
                    .padding(.leading, 20) // marginLeft="20dp"
                    .padding(.trailing, 20) // marginRight="20dp"
                
                // Name and video icon/button stack - matching Android LinearLayout
                HStack(spacing: 0) {
                    Text(displayName)
                        .font(.custom("Inter18pt-SemiBold", size: 16))
                        .foregroundColor(Color("TextColor"))
                        .lineLimit(1)
                    
                    Spacer()
                    
                    HStack(spacing: isExpanded ? 0 : 6) {
                        // Video icon - matching Android videosvgnew2 with marginEnd="22dp"
                        // Android: 26dp width, 16dp height, with polysvg inside
                        // Video icon is clickable and triggers expansion
                        Button(action: {
                            expandCallButton()
                        }) {
                            ZStack {
                                Image("videosvgnew2")
                                    .resizable()
                                    .renderingMode(.template)
                                    .foregroundColor(themeColor) // Use global theme color
                                    .scaledToFit()
                                    .frame(width: 26, height: 16)
                                
                                Image("polysvg")
                                    .resizable()
                                    .renderingMode(.template)
                                    .foregroundColor(.white)
                                    .scaledToFit()
                                    .frame(width: 5, height: 5)
                            }
                        }
                        
                        if isExpanded {
                            Button(action: {
                                // Call action - matching Android clickView onClick
                                print("📹 Video Calling: \(contact.fullName)")
                                onCallTapped?(contact)
                            }) {
                                ZStack {
                                    UnevenRoundedRectangle(
                                        cornerRadii: .init(
                                            topLeading: 100,
                                            bottomLeading: 100,
                                            bottomTrailing: 0,
                                            topTrailing: 0
                                        )
                                    )
                                    .fill(themeColor) // Use global theme color
                                    
                                    Text("Call")
                                        .font(.custom("Inter18pt-Bold", size: 16))
                                        .foregroundColor(.white)
                                }
                                .frame(width: callButtonWidth, height: 40, alignment: .center)
                            }
                        }
                    }
                    .padding(.trailing, isExpanded ? 0 : 22)
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.top, 10) // marginTop="10dp" from Android call1 LinearLayout
            .padding(.bottom, 10) // marginBottom="10dp" from Android call1 LinearLayout
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color("background_color"))
        .contentShape(Rectangle())
        .onTapGesture {
            // Clicking on row expands the call button (matching Android itemView onClick)
            if !isExpanded {
                expandCallButton()
            }
        }
    }
    
    // Expand call button animation matching Android expandViewFromLeft
    private func expandCallButton() {
        isExpanded = true
        // Android request: keep bg_rect width to 60dp (≈ 60pt in iOS)
        let finalWidth: CGFloat = 70
        
        // Animate width from 0 to finalWidth over 0.4 seconds (400ms)
        callButtonWidth = 0
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.4)) {
                self.callButtonWidth = finalWidth
            }
        }
    }
}

// MARK: - Tab handling helpers
extension videoCallView {
    private func handleLogTabClick() {
        withAnimation {
            selectedTab = .log
            isSearchVisible = false
        }
        searchText = ""
        callLogViewModel.fetchCallLogs(uid: Constant.SenderIdMy, force: true)
    }
    
    private func handleContactTabClick() {
        withAnimation {
            selectedTab = .contact
        }
        viewModel.fetchContactList(uid: Constant.SenderIdMy)
    }
    
    private func handleCallHistorySelection(entry: CallLogUserInfo) {
        wasBackLayoutVisibleBeforeHistory = isBackLayoutVisible
        wasTopHeaderVisibleBeforeHistory = isTopHeaderVisible
        selectedHistoryContact = entry
        selectedHistoryDateLabel = formattedHistoryDate(from: entry.date)
        
        let sortedHistory = entry.callHistory.sorted { first, second in
            let firstDate = CallHistoryFormatter.combinedDate(
                date: first.date.isEmpty ? entry.date : first.date,
                time: historyReferenceTime(for: first)
            )
            let secondDate = CallHistoryFormatter.combinedDate(
                date: second.date.isEmpty ? entry.date : second.date,
                time: historyReferenceTime(for: second)
            )
            
            switch (firstDate, secondDate) {
            case let (lhs?, rhs?):
                return lhs > rhs
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            default:
                return first.id > second.id
            }
        }
        
        selectedHistoryEntries = sortedHistory
        
        withAnimation(.easeInOut(duration: 0.35)) {
            isShowingCallHistory = true
            isBackLayoutVisible = true
            isTopHeaderVisible = wasTopHeaderVisibleBeforeHistory
        }
    }
    
    private func historyReferenceTime(for entry: CallHistoryEntry) -> String {
        if !entry.endTime.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return entry.endTime
        }
        if !entry.startTime.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return entry.startTime
        }
        return ""
    }
    
    private func clearHistorySelection(animated: Bool = true) {
        let resetState = {
            self.isShowingCallHistory = false
            self.selectedHistoryEntries = []
            self.selectedHistoryContact = nil
            self.selectedHistoryDateLabel = ""
            self.isBackLayoutVisible = self.wasBackLayoutVisibleBeforeHistory
            self.isTopHeaderVisible = self.wasTopHeaderVisibleBeforeHistory
            self.wasBackLayoutVisibleBeforeHistory = false
            self.wasTopHeaderVisibleBeforeHistory = false
        }
        
        if animated {
            withAnimation(.easeInOut(duration: 0.3)) {
                resetState()
            }
        } else {
            resetState()
        }
    }
    
    private func formattedHistoryDate(from rawDate: String) -> String {
        let inputFormatter = DateFormatter()
        inputFormatter.dateFormat = "yyyy-MM-dd"
        inputFormatter.locale = Locale(identifier: "en_US_POSIX")
        
        guard let date = inputFormatter.date(from: rawDate) else {
            return rawDate
        }
        
        if Calendar.current.isDateInToday(date) {
            return "Today"
        } else if Calendar.current.isDateInYesterday(date) {
            return "Yesterday"
        }
        
        let outputFormatter = DateFormatter()
        outputFormatter.dateFormat = "MMM d"
        outputFormatter.locale = Locale(identifier: "en_US_POSIX")
        return outputFormatter.string(from: date)
    }
    
    @ViewBuilder
    private func logEmptyStateView(text: String) -> some View {
        VStack {
            HStack {
                Text(text)
                    .font(.custom("Inter18pt-Medium", size: 14))
                    .foregroundColor(Color("TextColor"))
            }
            .padding(12)
            .background(Color("cardBackgroundColornew"))
            .cornerRadius(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    
    @ViewBuilder
    private func callHistoryEmptyStateView() -> some View {
        VStack {
            // CardView equivalent with wrap_content size and center positioning
            VStack(spacing: 0) {
                // "Call On Enclosure" text (initially hidden like Android visibility="gone")
                // This can be shown conditionally if needed
                
                // LinearLayout with marginTop="2dp" and horizontal orientation
                HStack(spacing: 0) {
                    Text("Press  ")
                        .font(.custom("Inter18pt-Medium", size: 14))
                        .foregroundColor(Color("TextColor"))
                    
                    Text("A - Z  ")
                        .font(.custom("Inter18pt-Medium", size: 14))
                        .foregroundColor(Color("TextColor"))
                    
                    Text("for contact")
                        .font(.custom("Inter18pt-Medium", size: 14))
                        .foregroundColor(Color("TextColor"))
                }
                .padding(.top, 2) // layout_marginTop="2dp"
            }
            .padding(12) // android:padding="12dp"
            .background(
                // Use a more contrasting background that works in both light and dark modes
                RoundedRectangle(cornerRadius: 20)
                    .fill(Color("cardBackgroundColornew"))
                    .shadow(
                        color: Color.black.opacity(0.1), // Light shadow for elevation
                        radius: 8, // Android elevation equivalent
                        x: 0,
                        y: 4
                    )
            )
            .overlay(
                // Add a subtle border for better visibility in light mode
                RoundedRectangle(cornerRadius: 20)
                    .stroke(Color.gray.opacity(0.2), lineWidth: 0.5)
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity) // layout_centerInParent="true" equivalent
    }
    
    private func startVideoCall(for contact: CallingContactModel) {
        // 🚫 Block check — do not call if receiver blocked me
        let myUid = Constant.SenderIdMy
        ApiService.checkIfBlocked(uid: myUid, receiverId: contact.uid) { isBlocked, _ in
            DispatchQueue.main.async {
                guard !isBlocked else {
                    Constant.showToast(message: "You cannot call this user")
                    return
                }
                // Persist contact info for callback from native Phone app Recents
                RecentCallContactStore.shared.saveFromOutgoingCall(
                    friendId: contact.uid,
                    fullName: contact.fullName,
                    photo: contact.photo,
                    fToken: contact.fToken,
                    voipToken: contact.voipToken,
                    deviceType: contact.deviceType,
                    mobileNo: contact.mobileNo,
                    isVideoCall: true
                )
                requestCameraAndMicrophonePermission { granted in
                    guard granted else {
                        Constant.showToast(message: "Camera and microphone permissions are required for video calls.")
                        return
                    }
                    let roomId = generateRoomId()
                    activeVideoCallPayload = VideoCallPayload(
                        receiverId: contact.uid,
                        receiverName: contact.fullName,
                        receiverPhoto: contact.photo,
                        receiverToken: contact.fToken,
                        receiverDeviceType: contact.deviceType,
                        receiverPhone: contact.mobileNo,
                        roomId: roomId,
                        isSender: true
                    )
                    sendVideoCallNotificationIfNeeded(
                        receiverToken: contact.fToken,
                        receiverDeviceType: contact.deviceType,
                        receiverId: contact.uid,
                        receiverPhone: contact.mobileNo,
                        roomId: roomId,
                        voipToken: contact.voipToken  // 🆕 Pass VoIP token for iOS CallKit
                    )
                }
            }
        }
    }

    private func startVideoCall(for entry: CallLogUserInfo) {
        // 🚫 Block check — do not call if receiver blocked me
        let myUid = Constant.SenderIdMy
        ApiService.checkIfBlocked(uid: myUid, receiverId: entry.friendId) { isBlocked, _ in
            DispatchQueue.main.async {
                guard !isBlocked else {
                    Constant.showToast(message: "You cannot call this user")
                    return
                }
                // Persist contact info for callback from native Phone app Recents
                RecentCallContactStore.shared.saveFromCallLogEntry(entry, isVideoCall: true)
                requestCameraAndMicrophonePermission { granted in
                    guard granted else {
                        Constant.showToast(message: "Camera and microphone permissions are required for video calls.")
                        return
                    }
                    let roomId = generateRoomId()
                    activeVideoCallPayload = VideoCallPayload(
                        receiverId: entry.friendId,
                        receiverName: entry.fullName,
                        receiverPhoto: entry.photo,
                        receiverToken: entry.fToken,
                        receiverDeviceType: entry.deviceType,
                        receiverPhone: entry.mobileNo,
                        roomId: roomId,
                        isSender: true
                    )
                    sendVideoCallNotificationIfNeeded(
                        receiverToken: entry.fToken,
                        receiverDeviceType: entry.deviceType,
                        receiverId: entry.friendId,
                        receiverPhone: entry.mobileNo,
                        roomId: roomId,
                        voipToken: entry.voipToken  // 🆕 Pass VoIP token for iOS CallKit
                    )
                }
            }
        }
    }
    
    private func requestCameraAndMicrophonePermission(_ completion: @escaping (Bool) -> Void) {
        // Custom permission dialog first, then system (when user starts video call) - camera then microphone
        AndroidStylePermissionManager.shared.requestPermissionWithDialogFromTopVC(for: .camera) { cameraGranted in
            guard cameraGranted else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            AndroidStylePermissionManager.shared.requestPermissionWithDialogFromTopVC(for: .microphone) { micGranted in
                DispatchQueue.main.async { completion(micGranted) }
            }
        }
    }
    
    private func sendVideoCallNotificationIfNeeded(
        receiverToken: String,
        receiverDeviceType: String,
        receiverId: String,
        receiverPhone: String,
        roomId: String,
        voipToken: String? = nil  // 🆕 VoIP token for iOS CallKit
    ) {
        let sleepKey = UserDefaults.standard.string(forKey: Constant.sleepKey) ?? ""
        guard sleepKey != Constant.sleepKey else { return }
        // #20: the app gets no push tokens any more; the server pushes by the receiver's uid.
        guard !receiverId.isEmpty || !receiverToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        
        MessageUploadService.shared.sendVideoCallNotification(
            receiverToken: receiverToken,
            receiverDeviceType: receiverDeviceType,
            receiverId: receiverId,
            receiverPhone: receiverPhone,
            roomId: roomId,
            voipToken: voipToken  // 🆕 Pass VoIP token
        )
    }
    
    private func generateRoomId() -> String {
        CallRoomId.make()
    }
}

// VideoCallLogLongPressDialog - Matching Android childcalllog_row_dialogue.xml
extension videoCallView {
    struct VideoCallLogLongPressDialog: View {
        let callLog: CallLogUserInfo
        let position: CGPoint
        let logType: CallLogViewModel.LogType
        @Binding var isShowing: Bool
        let onDelete: () -> Void
        
        // Calculate adjusted offset X - full width (match_parent)
        private func adjustedOffsetX(in geometry: GeometryProxy) -> CGFloat {
            return 0 // Full width, no horizontal offset
        }
        
        // Calculate adjusted offset Y
        private func adjustedOffsetY(in geometry: GeometryProxy) -> CGFloat {
            let callLogCardHeight: CGFloat = 82 // Call log card with padding
            let deleteButtonHeight: CGFloat = 83 // Button (48) + margins (10+25)
            let dialogHeight = callLogCardHeight + deleteButtonHeight // ~165
            let padding: CGFloat = 20
            let frame = geometry.frame(in: .global)
            let localY = position.y - frame.minY
            let centeredY = localY - (callLogCardHeight / 2) // Center card at touch point
            let maxY = geometry.size.height - dialogHeight - padding
            return min(max(centeredY, padding), maxY)
        }
        
        private var callStatusIconName: String {
            switch callLog.callingFlag {
            case "0":
                return "outgoingcall"
            case "1":
                return "incomingcall"
            case "2":
                return "miss_call_svg"
            default:
                return "incomingcall"
            }
        }
        
        private var callStatusColor: Color {
            switch callLog.callingFlag {
            case "0", "1":
                return Color(hex: "#0FA430")
            case "2":
                return Color(hex: "#EC0000")
            default:
                return Color("TextColor")
            }
        }
        
        private var formattedTime: String {
            let rawTime = callLog.endTime.isEmpty ? callLog.startTime : callLog.endTime
            guard !rawTime.isEmpty else { return "--" }
            return CallHistoryFormatter.formattedTime(from: rawTime)
        }
        
        var body: some View {
            GeometryReader { geometry in
                ZStack(alignment: .topLeading) {
                    // Blurred background overlay
                    Color.black.opacity(0.3)
                        .background(.ultraThinMaterial)
                        .ignoresSafeArea()
                        .zIndex(0)
                        .onTapGesture {
                            withAnimation(.easeOut(duration: 0.2)) {
                                isShowing = false
                            }
                        }
                    
                    // Dialog content
                    VStack(spacing: 0) {
                        // Call log card view (matching childcalllog_row_dialogue.xml)
                        VStack(spacing: 0) {
                            // LinearLayout with marginStart="26dp" marginTop="10dp" marginEnd="24dp" marginBottom="15dp"
                            HStack(spacing: 0) {
                                // FrameLayout id="themeBorder" - profile image with border
                                // marginStart="1dp" marginEnd="16dp" padding="2dp"
                                CallLogContactCardView(image: callLog.photo, themeColor: callLog.themeColor)
                                    .padding(.leading, 1) // marginStart="1dp"
                                    .padding(.trailing, 16) // marginEnd="16dp"
                                
                                // Vertical LinearLayout for name/time
                                VStack(alignment: .leading, spacing: 0) {
                                    // TextView id="name" - Name
                                    // fontFamily="@font/inter_bold" textSize="16sp" lineHeight="18dp"
                                    let displayName = Constant.formatNameWithYou(uid: callLog.friendId, fullName: callLog.fullName)
                                    Text(displayName.count > 22 ? String(displayName.prefix(22)) + "..." : displayName)
                                        .font(.custom("Inter18pt-SemiBold", size: 16))
                                        .foregroundColor(Color("TextColor"))
                                        .lineLimit(1)
                                        .frame(height: 18) // lineHeight="18dp"
                                    
                                    // Horizontal LinearLayout with marginTop="4dp"
                                    HStack(spacing: 8) {
                                        // ImageView id="calling_flag" - Call status icon
                                        // layout_weight="4" height="15dp"
                                        Image(callStatusIconName)
                                            .resizable()
                                            .renderingMode(.template)
                                            .foregroundColor(callStatusColor)
                                            .frame(width: 17, height: 15, alignment: .leading)
                                        
                                        // TextView id="endTime" - Time
                                        // layout_weight="1" textSize="13sp" fontFamily="@font/inter_medium"
                                        Text(formattedTime)
                                            .font(.custom("Inter18pt-Medium", size: 13))
                                            .foregroundColor(Color("TextColor"))
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .padding(.top, 4) // layout_marginTop="4dp"
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                
                                // Video call icon (matching Android pollyy LinearLayout)
                                Spacer()
                                
                                ZStack {
                                    Image("videosvgnew2")
                                        .resizable()
                                        .renderingMode(.template)
                                        .foregroundColor(Color(hex: Constant.themeColor)) // Use global theme color
                                        .scaledToFit()
                                        .frame(width: 26, height: 16)
                                    Image("polysvg")
                                        .resizable()
                                        .renderingMode(.template)
                                        .foregroundColor(.white)
                                        .scaledToFit()
                                        .frame(width: 5, height: 5)
                                }
                                .padding(.trailing, 22)
                            }
                            .padding(.leading, 26) // marginStart="26dp"
                            .padding(.top, 10) // marginTop="10dp"
                            .padding(.trailing, 24) // marginEnd="24dp"
                            .padding(.bottom, 15) // marginBottom="15dp"
                        }
                        .background(Color("BackgroundColor"))
                        .shadow(color: Color.black.opacity(0.15), radius: 10, x: 0, y: 5)
                        
                        // Delete button (deletecardview)
                        // layout_marginHorizontal="20dp" layout_marginTop="10dp" layout_marginBottom="25dp"
                        Button(action: {
                            withAnimation(.easeOut(duration: 0.2)) {
                                onDelete()
                            }
                        }) {
                            HStack(spacing: 0) {
                                Spacer()
                                
                                // ImageView - delete icon
                                // width="26.5dp" height="24dp" layout_marginEnd="2dp"
                                Image("baseline_delete_forever_24")
                                    .renderingMode(.template)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 26.5, height: 24)
                                    .foregroundColor(Color("gray3"))
                                    .padding(.trailing, 2)
                                
                                // TextView - "Delete" text
                                // textSize="16sp" fontFamily="@font/inter" textStyle="bold"
                                Text("Delete")
                                    .font(.custom("Inter18pt-Bold", size: 16))
                                    .foregroundColor(Color("TextColor"))
                                
                                Spacer()
                            }
                            .frame(height: 48) // layout_height="48dp"
                            .frame(maxWidth: .infinity)
                            .background(Color("dxForward"))
                            .cornerRadius(20) // cardCornerRadius="20dp"
                        }
                        .buttonStyle(PlainButtonStyle())
                        .padding(.horizontal, 20) // layout_marginHorizontal="20dp"
                        .padding(.top, 10) // layout_marginTop="10dp"
                        .padding(.bottom, 25) // layout_marginBottom="25dp"
                    }
                    .frame(maxWidth: .infinity)
                    .background(Color.clear)
                    .offset(x: adjustedOffsetX(in: geometry), y: adjustedOffsetY(in: geometry))
                    .zIndex(1)
                }
            }
        }
    }
}
