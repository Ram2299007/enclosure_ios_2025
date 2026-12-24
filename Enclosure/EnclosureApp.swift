//
//  EnclosureApp.swift
//  Enclosure
//
//  Created by Ram Lohar on 14/03/25.
//

import SwiftUI
import UserNotifications
import FirebaseCore
import FirebaseMessaging
import CallKit
import AVFoundation

// AppDelegate to lock orientation to portrait only and handle Firebase
class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        return .portrait
    }
    
    // CRITICAL: DON'T override scene configuration - use default to ensure proper notification delivery
    // Scene configuration is handled in Info.plist
    
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey : Any]? = nil) -> Bool {
        // App Store purchases: renewals and approvals that arrive while the app runs or was closed
        Task { @MainActor in StoreManager.shared.start() }
        NSLog("🚨🚨🚨 [ENCLOSURE_APP] ========================================")
        NSLog("🚨 [ENCLOSURE_APP] APP LAUNCHED - LOGGING TEST")
        NSLog("🚨🚨🚨 [ENCLOSURE_APP] ========================================")
        NSLog("📤 [AppDelegate] didFinishLaunchingWithOptions CALLED")
        SessionGuard.check()   // #12: no login carried over from a backup of another device
        ICloudBackup.registerBackgroundTask()   // #12 automatic iCloud backups (must be registered during launch)
        ICloudBackup.schedule()
        #if DEBUG
        // #12 test hook (Debug only): `-backupTest <password> [-backupInspect <file in Documents>]`
        // makes a backup into Documents/backup_test.encbak and inspects a backup file; logs counts.
        if let pw = UserDefaults.standard.string(forKey: "backupTest"), !pw.isEmpty {
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                do {
                    let (url, r, code) = try ChatBackup.create(password: pw, includeMedia: true)
                    try? code.write(to: docs.appendingPathComponent("backup_test_code.txt"), atomically: true, encoding: .utf8)
                    let dest = docs.appendingPathComponent("backup_test.encbak")
                    try? FileManager.default.removeItem(at: dest)
                    try FileManager.default.moveItem(at: url, to: dest)
                    NSLog("🧪 [BackupTest] created \(r.messages) messages, \(r.media) media")
                    let own = try ChatBackup.inspect(dest, password: pw)
                    NSLog("🧪 [BackupTest] own file inspects as \(own.messages) messages, \(own.media) media")
                    do { _ = try ChatBackup.inspect(dest, password: pw + "x"); NSLog("🧪 [BackupTest] WRONG PASSWORD ACCEPTED") }
                    catch { NSLog("🧪 [BackupTest] wrong password refused: \(error.localizedDescription)") }
                    if let other = UserDefaults.standard.string(forKey: "backupInspect"), !other.isEmpty {
                        let o = try ChatBackup.inspect(docs.appendingPathComponent(other), password: pw)
                        NSLog("🧪 [BackupTest] \(other) inspects as \(o.messages) messages, \(o.media) media")
                    }
                } catch {
                    NSLog("🧪 [BackupTest] FAILED: \(error)")
                }
            }
        }
        // #12 test hook (Debug only): `-openChatBackup 1` shows the Chat backup screen,
        // `-openChatBackup restore` the after-login restore screen (for Simulator screenshots).
        if let which = UserDefaults.standard.string(forKey: "openChatBackup"), !which.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                let root = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }.first
                var top = root
                while let p = top?.presentedViewController { top = p }
                let view: AnyView = which == "restore"
                    ? AnyView(RestoreBackupView { top?.presentedViewController?.dismiss(animated: true) })
                    : which == "pay"   // `-openChatBackup pay`: the Premium plans screen
                    ? AnyView(NavigationStack { PayView() })
                    : which == "ad"   // `-openChatBackup ad`: the Post Advertise screen (App Store packs)
                    ? AnyView(PostAdvertiseView())
                    : which == "number"   // `-openChatBackup number`: the login phone-number screen
                    ? AnyView(NavigationStack { whatsYourNumber() })
                    : which == "login"   // `-openChatBackup login`: the sign-in screen
                    ? AnyView(NavigationStack { OnboardingView() })
                    : which == "verify"   // `-openChatBackup verify`: "Add your phone number" (cannot be skipped)
                    ? AnyView(NavigationStack { VerifyNumberPromptView(fromHome: true) })
                    : which == "settings"   // `-openChatBackup settings`: Settings (number row, number check card)
                    ? AnyView(NavigationStack { SettingsView() })
                    : AnyView(NavigationStack { ChatBackupView() })
                let host = UIHostingController(rootView: view)
                host.modalPresentationStyle = .fullScreen
                top?.present(host, animated: false)
            }
        }
        // Test hook (Debug only): `-reportTest user:11` shows the Report sheet; `-reportTest send:user:11:spam`
        // sends that report without the sheet (logs "🧪 [ReportTest]").
        if let spec = UserDefaults.standard.string(forKey: "reportTest"), !spec.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { ReportManager.debugTest(spec) }
        }
        // Test hook (Debug only): `-otpSendTest +8600000000123` runs the login "Send code" request,
        // so a country without SMS shows the "Coming soon for your country" toast.
        if let number = UserDefaults.standard.string(forKey: "otpSendTest"), !number.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                let vm = SendOTPViewModel()
                EnclosureApp.otpTestModel = vm
                vm.sendOTP(mobileNo: number, cID: "1", cCode: "+86")
            }
        }
        // #12 test hook (Debug only): `-icloudTest <password>` sets the backup password (new key),
        // backs up to iCloud, finds the file, checks a wrong password, restores with the password
        // and with the recovery code (restore only adds missing rows). Logs "🧪 [ICloudTest]".
        if let pw = UserDefaults.standard.string(forKey: "icloudTest"), !pw.isEmpty {
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                func log(_ s: String) { NSLog("🧪 [ICloudTest] \(s)") }
                log("signed in: \(ICloudBackup.isSignedIn), uid: \(ICloudBackup.uid)")
                do {
                    log("container folder: \(try ICloudBackup.folder().path)")
                    let code = try ICloudBackup.setPassword(pw)
                    let r = try ICloudBackup.backupNow()
                    log("backed up \(r.messages) messages, \(r.media) media, size \(ICloudBackup.lastBackupSize)")
                    log("upload problem: \(ICloudBackup.uploadProblem(wait: 20) ?? "none (uploaded)")")
                    let sem = DispatchSemaphore(value: 0)
                    var found: ICloudBackup.Info?
                    ICloudBackup.find(timeout: 30) { res in
                        if case .success(let i) = res { found = i } else if case .failure(let e) = res { log("find error: \(e)") }
                        sem.signal()
                    }
                    sem.wait()
                    guard let info = found else { log("FAILED: backup not found in iCloud"); return }
                    log("found \(info.url.lastPathComponent) size \(info.size) date \(String(describing: info.date))")
                    do { _ = try ICloudBackup.restore(info, secret: pw + "x"); log("WRONG PASSWORD ACCEPTED") }
                    catch { log("wrong password refused: \(error.localizedDescription)") }
                    let a = try ICloudBackup.restore(info, secret: pw)
                    log("restore with password OK: \(a.messages) new messages, \(a.media) new media")
                    let b = try ICloudBackup.restore(info, secret: code)
                    log("restore with recovery code OK: \(b.messages) new messages, \(b.media) new media")
                    log("key kept after restore: \(ICloudBackup.hasKey)")
                    log("PASSED")
                } catch {
                    log("FAILED: \(error.localizedDescription)")
                }
            }
        }
        // Test hook (Debug only): `-sendTest "<to uid>|<text>"` sends a text through the inbox,
        // copying the shape of my last own text in that chat (for tests without tapping).
        if let spec = UserDefaults.standard.string(forKey: "sendTest"), let bar = spec.firstIndex(of: "|") {
            let to = String(spec[..<bar]), text = String(spec[spec.index(after: bar)...])
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                let me = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
                guard var b = LocalMessageStore.shared.page(chatUid: to, limit: 200)
                        .first(where: { ($0["uid"] as? String) == me && ($0["dataType"] as? String ?? "").lowercased() == "text" }) else {
                    NSLog("🧪 [SendTest] no own text in chat \(to) to copy"); return
                }
                let now = Int64(Date().timeIntervalSince1970 * 1000)
                b["modelId"] = "sendtest\(now)"
                b["message"] = text
                b["timestamp"] = now
                b.removeValue(forKey: "emojiModel"); b.removeValue(forKey: "emojiCount")
                // Same path as the send button (inbox + PHP metadata, so the receiver's chat list
                // shows the unread count and time).
                b["id"] = b["modelId"]
                let f = DateFormatter(); f.dateFormat = "hh:mm a"
                b["time"] = f.string(from: Date()).lowercased()
                guard let model = ChattingScreen.parseMessageFromDict(b, messageId: "sendtest\(now)") else {
                    NSLog("🧪 [SendTest] could not build the message"); return
                }
                InboxClient.shared.start()
                MessageUploadService.shared.uploadMessage(model: model, userFTokenKey: "") { ok, err in
                    NSLog("🧪 [SendTest] sent \(model.id) to \(to): \(ok) \(err ?? "")")
                }
            }
        }
        // #19 test hook (Debug builds only): `-groupCallTest <call room id> [-groupCallVideo 1]`
        // opens the group call screen for that call (the Simulator can't do 1:1 calls).
        if let call = UserDefaults.standard.string(forKey: "groupCallTest"), !call.isEmpty {
            let video = UserDefaults.standard.bool(forKey: "groupCallVideo")
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                GroupCallPresenter.start(callRoomId: call, myPeerId: "ios-test-" + UUID().uuidString.prefix(8),
                                         video: video, others: [])
            }
        }
        #endif
        print("🚨🚨🚨 [ENCLOSURE_APP] ========================================")
        print("🚨 [ENCLOSURE_APP] APP LAUNCHED - LOGGING TEST")
        print("🚨🚨🚨 [ENCLOSURE_APP] ========================================")
        print("📤 [AppDelegate] didFinishLaunchingWithOptions CALLED")
        NSLog("📤 [AppDelegate] Launch options: \(launchOptions ?? [:])")
        print("📤 [AppDelegate] Launch options: \(launchOptions ?? [:])")
        
        // Set notification center delegate to handle interactions
        UNUserNotificationCenter.current().delegate = NotificationDelegate.shared
        NSLog("📱 [AppDelegate] NotificationDelegate set")

        // #16: connect to the message inbox (no-op until the user has a session token)
        InboxClient.shared.start()
        ChatReset.check()   // server-wide fresh start for chats
        
        // Check if app was launched from remote notification (when app is terminated and user taps notification)
        if let remoteNotification = launchOptions?[.remoteNotification] as? [AnyHashable: Any] {
            print("📱 [AppDelegate] App launched from remote notification tap")
            print("📱 [AppDelegate] Remote notification keys: \(remoteNotification.keys.map { "\($0)" }.joined(separator: ", "))")
            
            // Convert to [String: Any] for processing
            let userInfo: [String: Any] = Dictionary(uniqueKeysWithValues: remoteNotification.compactMap { k, v in (k as? String).map { ($0, v) } })
            
            // Check if it's a chat notification
            let bodyKey = (userInfo["bodyKey"] as? String)?.lowercased() ?? ""
            if bodyKey == "chatting" {
                print("✅ [AppDelegate] Chat notification detected in launch options - will navigate after app is ready")
                
                // Store notification data and handle after app UI is ready
                // Longer delay to ensure ContentView has navigated to MainActivityOld
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    print("📱 [AppDelegate] Posting OpenChatFromNotification from launch options...")
                    print("📱 [AppDelegate] friendUidKey: \(userInfo["friendUidKey"] as? String ?? "nil")")
                    NotificationCenter.default.post(
                        name: NSNotification.Name("OpenChatFromNotification"),
                        object: nil,
                        userInfo: userInfo
                    )
                    print("✅ [AppDelegate] OpenChatFromNotification posted from launch")
                }
            }
        }
        
        // Check if app was launched from URL (this happens when app is terminated)
        // Note: When app launches from URL, iOS calls application(_:open:options:) AFTER this
        // But we also check here as a fallback
        if let url = launchOptions?[.url] as? URL {
            print("📤 [AppDelegate] App launched from URL in launchOptions: \(url)")
            if url.scheme == "enclosure" && url.host == "share" {
                print("📤 [AppDelegate] ✅ Launch URL matches - posting notification")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    NotificationCenter.default.post(name: NSNotification.Name("HandleSharedContent"), object: url)
                }
            }
        } else if launchOptions?[.remoteNotification] == nil {
            // Fallback: If app was just launched and Share Extension might have saved data,
            // check file container after a short delay (only if not launched from notification)
            print("📤 [AppDelegate] No URL or notification in launchOptions - will check file container as fallback")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                // Post notification without URL object to trigger UserDefaults check
                print("📤 [AppDelegate] Fallback: Posting HandleSharedContent notification")
                NotificationCenter.default.post(name: NSNotification.Name("HandleSharedContent"), object: nil)
            }
        }
        
        // Configure Firebase options to disable In-App Messaging (to suppress warnings)
        if FirebaseApp.app() == nil {
            // Only configure if not already configured
            FirebaseApp.configure()
        }
        
        // Firebase In-App Messaging has been removed from package dependencies
        // No need to configure it
        
        // Configure Firebase Manager
        FirebaseManager.shared.configure()
        
        // Register for remote notifications as soon as possible (if permission already granted).
        // This helps APNs token be ready before user reaches OTP screen.
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            if settings.authorizationStatus == .authorized {
                DispatchQueue.main.async {
                    UIApplication.shared.registerForRemoteNotifications()
                    print("📱 [APNS_TOKEN] registerForRemoteNotifications() called at launch (permission already granted)")
                }
            }
        }
        
        // 📞 VOIP PUSH: Initialize VoIP Push Manager for WhatsApp-style instant CallKit
        // This enables full-screen CallKit to appear IMMEDIATELY in background/lock screen
        NSLog("📞 [AppDelegate] ========================================")
        NSLog("📞 [AppDelegate] Initializing VoIP Push Manager")
        NSLog("📞 [AppDelegate] This enables instant CallKit in background")
        NSLog("📞 [AppDelegate] ========================================")
        print("📞 [AppDelegate] Starting VoIP Push registration...")
        
        VoIPPushManager.shared.start()
        
        // Handle VoIP token updates
        VoIPPushManager.shared.onVoIPTokenReceived = { token in
            NSLog("📞📞📞 [AppDelegate] ========================================")
            NSLog("📞 [AppDelegate] VoIP Token received!")
            NSLog("📞 [AppDelegate] Token: \(token)")
            NSLog("📞 [AppDelegate] ========================================")
            NSLog("📞 [AppDelegate] ⚠️ IMPORTANT: Send this token to backend")
            NSLog("📞 [AppDelegate] Backend must store it separately from FCM token")
            NSLog("📞 [AppDelegate] Backend must send VoIP pushes to APNs directly")
            NSLog("📞 [AppDelegate] ========================================")
            print("📞 [AppDelegate] VoIP Token: \(token)")
            
            // ✅ Send VoIP token to backend
            VoIPPushManager.shared.sendVoIPTokenToBackend()
        }
        
        NSLog("✅ [AppDelegate] VoIP Push Manager initialized successfully")
        print("✅ [AppDelegate] VoIP registration started")
        
        return true
    }
    
    // Handle remote notification registration
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let tokenString = deviceToken.map { String(format: "%02.2hhx", $0) }.joined()
        print("📱 [APNS_TOKEN] ✅✅✅✅✅ APNs device token received: \(tokenString)")
        print("📱 [APNS_TOKEN] ✅✅✅✅✅ Token length: \(deviceToken.count) bytes")
        NSLog("📱 [APNS_TOKEN] ✅✅✅✅✅ APNs device token received")
        
        Messaging.messaging().apnsToken = deviceToken
        print("📱 [APNS_TOKEN] APNs token set to Firebase Messaging")
        
        // Post notification that APNs token is available
        NotificationCenter.default.post(name: NSNotification.Name("APNsTokenReceived"), object: deviceToken)
        
        // Force FCM token refresh after APNs token is set (short delay so token is ready sooner)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            Messaging.messaging().token { token, error in
                if let error = error {
                    print("🚫 [APNS_TOKEN] Error fetching FCM token after APNs registration: \(error.localizedDescription)")
                } else if let token = token {
                    print("✅ [APNS_TOKEN] FCM token generated after APNs registration: \(token.prefix(50))...")
                    UserDefaults.standard.set(token, forKey: Constant.FCM_TOKEN)
                    // Post notification that FCM token is available
                    NotificationCenter.default.post(name: NSNotification.Name("FCMTokenReceived"), object: token)
                } else {
                    print("🚫 [APNS_TOKEN] FCM token is nil after APNs registration")
                }
            }
        }
    }
    
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        print("🚫 [APNS_TOKEN] ❌❌❌❌❌ Failed to register for remote notifications: \(error.localizedDescription)")
        print("🚫 [APNS_TOKEN] ❌❌❌❌❌ Error details: \(error)")
        NSLog("🚫 [APNS_TOKEN] ❌❌❌❌❌ Failed to register: \(error.localizedDescription)")
        
        // Post notification that registration failed
        NotificationCenter.default.post(name: NSNotification.Name("APNsTokenFailed"), object: error)
    }
    
    /// Handle FCM data payload (matching Android FirebaseMessagingService.onMessageReceived). For bodyKey == Constant.chatting, show local chat notification.
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any], fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        // CRITICAL: Use NSLog to ensure logs appear in Console.app even if Xcode console doesn't show them
        NSLog("🚨🚨🚨 [FCM] ============================================")
        NSLog("🚨 [FCM] NOTIFICATION RECEIVED IN APPDELEGATE!!!")
        // #16: fetch waiting messages from the inbox so they are stored on the phone
        InboxClient.shared.start()
        NSLog("🚨 [FCM] App State: \(application.applicationState.rawValue) (0=active, 1=inactive, 2=background)")
        NSLog("🚨🚨🚨 [FCM] ============================================")
        
        print("🚨🚨🚨 [FCM] ============================================")
        print("🚨 [FCM] NOTIFICATION RECEIVED IN APPDELEGATE!!!")
        print("🚨 [FCM] App State: \(application.applicationState.rawValue) (0=active, 1=inactive, 2=background)")
        print("🚨🚨🚨 [FCM] ============================================")
        
        // Post to NotificationCenter for SwiftUI scene to observe
        NotificationCenter.default.post(
            name: .remoteNotificationReceived,
            object: nil,
            userInfo: userInfo
        )
        
        let keys = userInfo.keys.map { "\($0)" }.joined(separator: ", ")
        let bodyKey = userInfo["bodyKey"] as? String
        
        NSLog("📱 [FCM] Full payload: \(userInfo)")
        print("📱 [FCM] Full payload: \(userInfo)")
        NSLog("📱 [FCM] Keys present: \(keys)")
        print("📱 [FCM] Keys present: \(keys)")
        NSLog("📱 [FCM] bodyKey = '\(bodyKey ?? "nil")'")
        print("📱 [FCM] bodyKey = '\(bodyKey ?? "nil")'")
        
        // Check if APS payload exists (required for Notification Service Extension)
        let hasAps = userInfo["aps"] != nil
        let hasAlert = (userInfo["aps"] as? [String: Any])?["alert"] != nil
        let hasMutableContent = ((userInfo["aps"] as? [String: Any])?["mutable-content"] as? Int) == 1
        
        NSLog("📱 [FCM] APS present: \(hasAps)")
        print("📱 [FCM] APS present: \(hasAps)")
        NSLog("📱 [FCM] APS alert present: \(hasAlert)")
        print("📱 [FCM] APS alert present: \(hasAlert)")
        NSLog("📱 [FCM] mutable-content: \(hasMutableContent)")
        print("📱 [FCM] mutable-content: \(hasMutableContent)")
        
        if hasAps && hasAlert && hasMutableContent {
            print("✅ [FCM] Notification Service Extension SHOULD be called (APS alert + mutable-content)")
        } else if hasAps && hasAlert {
            print("⚠️ [FCM] APS alert present but NO mutable-content - Service Extension will NOT be called")
        } else {
            print("⚠️ [FCM] Data-only notification (no APS alert) - Service Extension will NOT be called")
            print("⚠️ [FCM] Backend needs to send APS alert with mutable-content: 1 for Communication Notifications")
        }
        
        // Handle voice call notifications with CallKit
        // Check both bodyKey (data) and alert body (for user-visible notifications)
        let alertBody = (userInfo["aps"] as? [String: Any])?["alert"] as? [String: Any]
        let alertBodyText = (alertBody?["body"] as? String) ?? ""
        
        NSLog("🔍 [FCM] Checking bodyKey: '\(bodyKey ?? "nil")', alertBody: '\(alertBodyText)'")
        print("🔍 [FCM] Checking bodyKey: '\(bodyKey ?? "nil")', alertBody: '\(alertBodyText)'")
        
        let isVoiceCall = bodyKey == "Incoming voice call" || alertBodyText == "Incoming voice call"
        let isVideoCall = bodyKey == "Incoming video call" || alertBodyText == "Incoming video call"
        
        if isVoiceCall || isVideoCall {
            let callType = isVoiceCall ? "VOICE" : "VIDEO"
            NSLog("📞📞📞 [CallKit] ✅ \(callType) CALL NOTIFICATION DETECTED!")
            print("📞📞📞 [CallKit] ✅ \(callType) CALL NOTIFICATION DETECTED!")
            
            // Check toggle state from shared App Group UserDefaults
            let sharedDefaults = UserDefaults(suiteName: "group.com.enclosure.data")
            let isVoiceCallEnabled = sharedDefaults?.object(forKey: "voiceRadioKey") as? Bool ?? true
            let isVideoCallEnabled = sharedDefaults?.object(forKey: "videoRadioKey") as? Bool ?? true
            
            if isVoiceCall && !isVoiceCallEnabled {
                NSLog("🔇 [CallKit] Voice call SUPPRESSED - audio call toggle is OFF")
                completionHandler(.noData)
                return
            }
            if isVideoCall && !isVideoCallEnabled {
                NSLog("🔇 [CallKit] Video call SUPPRESSED - video call toggle is OFF")
                completionHandler(.noData)
                return
            }
            
            handleCallNotification(userInfo: userInfo, isVideoCall: isVideoCall, completionHandler: completionHandler)
            return
        } else {
            NSLog("⚠️ [FCM] NOT a call notification. bodyKey = '\(bodyKey ?? "nil")'")
            print("⚠️ [FCM] NOT a call notification. bodyKey = '\(bodyKey ?? "nil")'")
        }
        
        if bodyKey == Constant.chatting {
            print("📱 [CHAT_NOTIFICATION] AppDelegate: chat payload received - forwarding to FirebaseManager")
        } else if bodyKey == nil {
            print("📱 [FCM] bodyKey missing (use data-only FCM for chat so this is called)")
        }
        FirebaseManager.shared.handleRemoteNotification(userInfo: userInfo, completionHandler: completionHandler)
    }
    
    // MARK: - Handle Call Notification with CallKit
    private func handleCallNotification(userInfo: [AnyHashable: Any], isVideoCall: Bool, completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        let opened = E2EPush.openCall(userInfo)   // #19c
        guard E2EPush.callPushAcceptable(original: userInfo, opened: opened) else {   // #21
            NSLog("🚫 [CallKit] call push not sealed / not openable: ignored")
            completionHandler(.noData)
            return
        }
        let userInfo = opened
        let callType = isVideoCall ? "VIDEO" : "VOICE"
        NSLog("📞📞📞 [CallKit] ========== PROCESSING \(callType) CALL NOTIFICATION ==========")
        print("📞📞📞 [CallKit] ========== PROCESSING \(callType) CALL NOTIFICATION ==========")
        
        // Extract call data
        let callerName = (userInfo["name"] as? String) ?? "Unknown"
        let callerPhoto = (userInfo["photo"] as? String) ?? ""
        let roomId = (userInfo["roomId"] as? String) ?? ""
        let receiverId = (userInfo["receiverId"] as? String) ?? ""
        let receiverPhone = (userInfo["phone"] as? String) ?? ""

        VoIPPushManager.shared.registerIncomingCallContext(
            roomId: roomId,
            callerName: callerName,
            callerPhoto: callerPhoto,
            isVideoCall: isVideoCall
        )

        // Start observing for caller-cancel signal (Android parity) for FCM call path
        // Voice: removeCallNotification/<myUid>/<pushKey>
        // Video: removeVideoCallNotification/<myUid>/<pushKey>
        if isVideoCall {
            VoIPPushManager.shared.startObservingRemoveVideoCallNotification(roomId: roomId)
        } else {
            VoIPPushManager.shared.startObservingRemoveCallNotification(roomId: roomId)
        }
        
        NSLog("📞 [CallKit] Extracted data:")
        NSLog("   - Caller Name: '\(callerName)'")
        NSLog("   - Caller Photo: '\(callerPhoto)'")
        NSLog("   - Room ID: '\(roomId)'")
        NSLog("   - Receiver ID: '\(receiverId)'")
        NSLog("   - Receiver Phone: '\(receiverPhone)'")
        
        print("📞 [CallKit] Extracted data:")
        print("   - Caller Name: '\(callerName)'")
        print("   - Caller Photo: '\(callerPhoto)'")
        print("   - Room ID: '\(roomId)'")
        print("   - Receiver ID: '\(receiverId)'")
        print("   - Receiver Phone: '\(receiverPhone)'")
        
        print("📞 [CallKit] Caller: \(callerName)")
        print("📞 [CallKit] Room ID: \(roomId)")
        print("📞 [CallKit] Receiver ID: \(receiverId)")
        
        guard !roomId.isEmpty else {
            print("⚠️ [CallKit] Missing room ID - cannot process call")
            completionHandler(.failed)
            return
        }
        
        // CRITICAL: Pre-configure audio session BEFORE reporting to CallKit.
        // On cold start (app killed), AVAudioSession defaults to SoloAmbientSound.
        // When callservicesd creates a proxy session, it inherits this category and fails:
        //   "not allowed to play because it is a lock stopper"
        //   "insufficient privileges to take control"
        // Setting PlayAndRecord early fixes this. CallKit's didActivate will finalize.
        if !isVideoCall {
            do {
                let audioSession = AVAudioSession.sharedInstance()
                try audioSession.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth, .allowBluetoothA2DP])
                NSLog("✅ [CallKit] Pre-configured audio session for voice call (FCM path)")
            } catch {
                NSLog("⚠️ [CallKit] Audio pre-config failed (FCM path): \(error.localizedDescription)")
            }
        }
        
        // Report incoming call to CallKit
        CallKitManager.shared.reportIncomingCall(
            callerName: callerName,
            callerPhoto: callerPhoto,
            roomId: roomId,
            receiverId: receiverId,
            receiverPhone: receiverPhone,
            isVideoCall: isVideoCall
        ) { error, callUUID in
            if let error = error {
                print("❌ [CallKit] Failed to report call: \(error.localizedDescription)")
                completionHandler(.failed)
            } else {
                print("✅ [CallKit] Call reported successfully")
                if let uuid = callUUID {
                    print("✅ [CallKit] Call UUID: \(uuid.uuidString)")
                }
                completionHandler(.newData)
            }
        }
        
        // Set up answer callback
        CallKitManager.shared.onAnswerCall = { roomId, receiverId, receiverPhone, isVideoCall in
            print("📞 [CallKit] User answered call - Room: \(roomId)")

            // Start WebRTC session IMMEDIATELY for BOTH voice and video calls.
            // Audio/video connects in background BEFORE UI appears (like WhatsApp).
            if isVideoCall {
                ActiveCallManager.shared.startIncomingVideoSession(
                    roomId: roomId, receiverId: receiverId,
                    receiverPhone: receiverPhone, callerName: callerName, callerPhoto: callerPhoto
                )
                PendingCallManager.shared.setPendingVideoCall(
                    roomId: roomId, receiverId: receiverId,
                    receiverPhone: receiverPhone, callerName: callerName, callerPhoto: callerPhoto
                )
            } else {
                ActiveCallManager.shared.startIncomingSession(
                    roomId: roomId, receiverId: receiverId,
                    receiverPhone: receiverPhone, callerName: callerName, callerPhoto: callerPhoto
                )
                PendingCallManager.shared.setPendingVoiceCall(
                    roomId: roomId, receiverId: receiverId,
                    receiverPhone: receiverPhone, callerName: callerName, callerPhoto: callerPhoto
                )
            }

            // Post notification to open voice call screen
            DispatchQueue.main.async {
                let callData: [String: String] = [
                    "roomId": roomId,
                    "receiverId": receiverId,
                    "receiverPhone": receiverPhone,
                    "callerName": callerName,
                    "callerPhoto": callerPhoto,
                    "isVideoCall": isVideoCall ? "1" : "0"
                ]
                NotificationCenter.default.post(
                    name: NSNotification.Name("AnswerIncomingCall"),
                    object: nil,
                    userInfo: callData
                )
            }
        }
        
        // Set up decline callback
        CallKitManager.shared.onDeclineCall = { roomId in
            print("📞 [CallKit] User declined call - Room: \(roomId)")
            // Handle call decline (e.g., notify server)
        }
    }
    
    // Handle URL schemes (for Share Extension)
    func application(_ app: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey : Any] = [:]) -> Bool {
        NSLog("📤📤📤 [AppDelegate] ====== application(_:open:options:) CALLED ======")
        print("📤 [AppDelegate] ====== application(_:open:options:) CALLED ======")
        NSLog("📤 [AppDelegate] URL: \(url)")
        print("📤 [AppDelegate] URL: \(url)")
        NSLog("📤 [AppDelegate] URL scheme: \(url.scheme ?? "nil")")
        print("📤 [AppDelegate] URL scheme: \(url.scheme ?? "nil")")
        NSLog("📤 [AppDelegate] URL host: \(url.host ?? "nil")")
        print("📤 [AppDelegate] URL host: \(url.host ?? "nil")")
        NSLog("📤 [AppDelegate] Options: \(options)")
        print("📤 [AppDelegate] Options: \(options)")
        
        if url.scheme == "enclosure" && url.host == "share" {
            NSLog("📤 [AppDelegate] ✅ URL matches enclosure://share - posting notification")
            print("📤 [AppDelegate] ✅ URL matches enclosure://share - posting notification")
            // Post notification to handle shared content
            // File container is fast - minimal delay needed
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                NSLog("📤 [AppDelegate] ⏰ Posting HandleSharedContent notification after delay...")
                print("📤 [AppDelegate] ⏰ Posting HandleSharedContent notification after delay...")
                NotificationCenter.default.post(name: NSNotification.Name("HandleSharedContent"), object: url)
                NSLog("📤 [AppDelegate] ✅ Notification posted: HandleSharedContent")
                print("📤 [AppDelegate] ✅ Notification posted: HandleSharedContent")
            }
            return true
        }

        NSLog("📤 [AppDelegate] ⚠️ URL does not match enclosure://share")
        print("📤 [AppDelegate] ⚠️ URL does not match enclosure://share")
        return false
    }
    
    // Handle app becoming active (when Share Extension opens app that's already running)
    func applicationDidBecomeActive(_ application: UIApplication) {
        NSLog("📤📤📤 [AppDelegate] applicationDidBecomeActive CALLED")
        InboxClient.shared.start()   // #16: (re)connect to the message inbox when the app comes back
        ChatReset.check()
        print("📤 [AppDelegate] applicationDidBecomeActive CALLED")
        // Check for shared content when app becomes active
        // File container is fast - minimal delay needed
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            NSLog("📤 [AppDelegate] ⏰ Checking for shared content after becoming active...")
            print("📤 [AppDelegate] ⏰ Checking for shared content after becoming active...")
            NotificationCenter.default.post(name: NSNotification.Name("HandleSharedContent"), object: nil)
        }
    }
}

// Note: Using default scene configuration from Info.plist for proper notification delivery

// Custom notification name for remote notifications
extension Notification.Name {
    static let remoteNotificationReceived = Notification.Name("RemoteNotificationReceived")
}

@main
struct EnclosureApp: App {
    static var otpTestModel: SendOTPViewModel?   // keeps the -otpSendTest request alive
    let persistenceController = PersistenceController.shared
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    /// A new id rebuilds the whole screen tree from the splash: used after logout / account deletion
    /// (the main screen can sit deep in the login navigation stack, so only a fresh root is safe).
    @State private var rootId = UUID()
    @Environment(\.scenePhase) var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .id(rootId)
                .environment(\.managedObjectContext, persistenceController.container.viewContext)
                .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ForceLogout"))) { _ in
                    rootId = UUID()
                }
                .lockOrientationToPortrait()
                .onReceive(NotificationCenter.default.publisher(for: .remoteNotificationReceived)) { notification in
                    NSLog("🚨🚨🚨 [SCENE] Remote notification received via custom NotificationCenter event!")
                    print("🚨🚨🚨 [SCENE] Remote notification received via custom NotificationCenter event!")
                    
                    if let userInfo = notification.userInfo as? [AnyHashable: Any] {
                        NSLog("📱 [SCENE] Forwarding notification with bodyKey: \(userInfo["bodyKey"] as? String ?? "nil")")
                        print("📱 [SCENE] Forwarding notification with bodyKey: \(userInfo["bodyKey"] as? String ?? "nil")")
                    }
                }
                .onChange(of: scenePhase) { newPhase in
                    NSLog("📤📤📤 [EnclosureApp] Scene phase changed to: \(String(describing: newPhase))")
                    print("📤 [EnclosureApp] Scene phase changed to: \(String(describing: newPhase))")
                    
                    if newPhase == .background {
                        ICloudBackup.schedule()   // #12: keep the next automatic backup queued
                    }
                    if newPhase == .active {
                        NSLog("📤📤📤 [EnclosureApp] App became ACTIVE - checking for shared content...")
                        print("📤 [EnclosureApp] App became ACTIVE - checking for shared content...")
                        
                        // Sync badge count with delivered notifications
                        BadgeManager.shared.syncBadgeWithNotificationCenter()
                        
                        // Check for shared content when app becomes active
                        // File container is fast - minimal delay needed
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                            NSLog("📤📤📤 [EnclosureApp] Posting HandleSharedContent notification from scene phase change")
                            print("📤 [EnclosureApp] Posting HandleSharedContent notification from scene phase change")
                            NotificationCenter.default.post(name: NSNotification.Name("HandleSharedContent"), object: nil)
                        }
                    }
                }
        }
    }
}
