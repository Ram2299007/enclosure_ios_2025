//
//  VoIPPushManager.swift
//  Enclosure
//
//  Created for handling VoIP Push Notifications (PushKit)
//  This enables WhatsApp-style instant CallKit in background/lock screen
//

import Foundation
import PushKit
import CallKit
import UIKit
import AVFoundation
import UserNotifications
import os.log

class VoIPPushManager: NSObject {
    static let shared = VoIPPushManager()
    
    private let pushRegistry = PKPushRegistry(queue: .main)
    private var voipToken: String?

    private var cancelSignalToken: NSObjectProtocol?   // #16h-2: cancel through the realtime inbox
    private var answeredSignalToken: NSObjectProtocol?   // Enclosure Web: the call was taken on another device
    private var callAnswered = false

    private struct PendingCallContext {
        let callerName: String
        let callerPhoto: String
        let isVideoCall: Bool
        var callerUid: String = ""
    }
    private var pendingCallContextByRoomId: [String: PendingCallContext] = [:]
    
    // Completion handler for token updates
    var onVoIPTokenReceived: ((String) -> Void)?
    
    override init() {
        super.init()
        NSLog("📞 [VoIP] VoIPPushManager initializing...")
        print("📞 [VoIP] VoIPPushManager initializing...")
    }
    
    func start() {
        NSLog("📞 [VoIP] ========================================")
        NSLog("📞 [VoIP] Starting VoIP Push Registration")
        NSLog("📞 [VoIP] ========================================")
        
        print("📞 [VoIP] Starting VoIP Push Registration")
        
        configure()
        
        NSLog("📞 [VoIP] PushKit registry configured for VoIP")
        print("📞 [VoIP] PushKit registry configured")
    }
    
    func configure() {
        pushRegistry.delegate = self
        pushRegistry.desiredPushTypes = [.voIP]
    }
    
    func getVoIPToken() -> String? {
        return voipToken
    }
}

extension VoIPPushManager {
    func registerIncomingCallContext(roomId: String, callerName: String, callerPhoto: String, isVideoCall: Bool, callerUid: String = "") {
        let trimmedRoomId = roomId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRoomId.isEmpty else { return }
        // keep a caller uid we already know when a later call (notification tap) has none
        let knownUid = callerUid.isEmpty ? (pendingCallContextByRoomId[trimmedRoomId]?.callerUid ?? "") : callerUid
        pendingCallContextByRoomId[trimmedRoomId] = PendingCallContext(
            callerName: callerName,
            callerPhoto: callerPhoto,
            isVideoCall: isVideoCall,
            callerUid: knownUid
        )
    }

    func clearIncomingCallContext(roomId: String) {
        let trimmedRoomId = roomId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRoomId.isEmpty else { return }
        pendingCallContextByRoomId.removeValue(forKey: trimmedRoomId)
    }

    func showMissedCallNotificationIfPossible(roomId: String) {
        let trimmedRoomId = roomId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRoomId.isEmpty else { return }
        guard let ctx = pendingCallContextByRoomId[trimmedRoomId] else { return }

        if #available(iOS 15.0, *) {
            CommunicationNotificationManager.shared.createMissedCallCommunicationNotification(
                callerName: ctx.callerName,
                callerPhotoUrl: ctx.callerPhoto,
                roomId: trimmedRoomId,
                isVideoCall: ctx.isVideoCall
            ) { success in
                if success {
                    NSLog("✅ [VoIP] Missed call notification scheduled (INSendMessageIntent-style). roomId=\(trimmedRoomId)")
                } else {
                    NSLog("⚠️ [VoIP] Missed call Communication Notification failed, using fallback")
                    self.showMissedCallNotificationFallback(roomId: trimmedRoomId, ctx: ctx)
                }
            }
        } else {
            showMissedCallNotificationFallback(roomId: trimmedRoomId, ctx: ctx)
        }
    }

    /// Fallback: plain notification when iOS < 15 or when Communication Notification fails
    private func showMissedCallNotificationFallback(roomId: String, ctx: PendingCallContext) {
        let content = UNMutableNotificationContent()
        content.title = ctx.callerName
        content.body = ctx.isVideoCall ? "☎️ Missed video call" : "☎️ Missed voice call"
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "missed_call_\(roomId)",
            content: content,
            trigger: nil
        )

        UNUserNotificationCenter.current().add(request) { error in
            if let error = error {
                NSLog("⚠️ [VoIP] Failed to schedule missed call notification: \(error.localizedDescription)")
            } else {
                NSLog("✅ [VoIP] Missed call notification scheduled. roomId=\(roomId)")
            }
        }
    }
}

// MARK: - PKPushRegistryDelegate
extension VoIPPushManager: PKPushRegistryDelegate {
    
    /// Called when VoIP push token is received or updated
    func pushRegistry(_ registry: PKPushRegistry, 
                     didUpdate pushCredentials: PKPushCredentials, 
                     for type: PKPushType) {
        guard type == .voIP else {
            NSLog("⚠️ [VoIP] Received credentials for non-VoIP type: \(type)")
            return
        }
        
        // Convert token data to hex string
        let token = pushCredentials.token.map { String(format: "%02x", $0) }.joined()
        voipToken = token
        
        NSLog("📞📞📞 [VoIP] ========================================")
        NSLog("📞 [VoIP] VoIP PUSH TOKEN RECEIVED!")
        NSLog("📞 [VoIP] ========================================")
        NSLog("📞 [VoIP] Token: \(token)")
        NSLog("📞 [VoIP] Token Length: \(token.count) characters")
        NSLog("📞 [VoIP] ========================================")
        NSLog("📞 [VoIP] IMPORTANT: Send this token to your backend!")
        NSLog("📞 [VoIP] Store it separately from FCM token")
        NSLog("📞 [VoIP] Backend must send VoIP pushes to APNs directly")
        NSLog("📞 [VoIP] ========================================")
        
        print("📞📞📞 [VoIP] VoIP Token: \(token)")
        
        // Save to UserDefaults for easy access
        UserDefaults.standard.set(token, forKey: "voipPushToken")
        UserDefaults.standard.synchronize()
        
        // Notify callback
        onVoIPTokenReceived?(token)
        
        // TODO: Send to your backend API
        // Example: sendVoIPTokenToBackend(token)
    }
    
    /// Called when VoIP push is received - THIS IS WHERE THE MAGIC HAPPENS!
    func pushRegistry(_ registry: PKPushRegistry, 
                     didReceiveIncomingPushWith payload: PKPushPayload, 
                     for type: PKPushType, 
                     completion: @escaping () -> Void) {
        guard type == .voIP else {
            NSLog("⚠️ [VoIP] Received push for non-VoIP type: \(type)")
            completion()
            return
        }
        
        CallLogger.log("======== INCOMING VOIP PUSH RECEIVED! ========", category: .voip)
        CallLogger.log("App State: \(UIApplication.shared.applicationState.rawValue) (0=active, 1=inactive, 2=background)", category: .voip)
        NSLog("📞📞📞 [VoIP] ========================================")
        NSLog("📞 [VoIP] INCOMING VOIP PUSH RECEIVED!")
        NSLog("📞 [VoIP] App State: \(UIApplication.shared.applicationState.rawValue) (0=active, 1=inactive, 2=background)")
        NSLog("📞 [VoIP] ========================================")
        
        print("📞📞📞 [VoIP] INCOMING VOIP PUSH!")
        
        // #19c: the caller and the call room id come end-to-end encrypted ("e2c").
        let userInfo = E2EPush.openCall(payload.dictionaryPayload)
        // #21: a forged or unopenable call push must not ring with made-up names.
        guard E2EPush.callPushAcceptable(original: payload.dictionaryPayload, opened: userInfo) else {
            NSLog("🚫 [VoIP] call push not sealed / not openable: rejected")
            CallKitManager.shared.reportRejectedCall { completion() }
            return
        }
        
        CallLogger.log("Full Payload: \(userInfo)", category: .voip)
        NSLog("📞 [VoIP] Full Payload: \(userInfo)")
        print("📞 [VoIP] Payload: \(userInfo)")
        
        // Extract call data from payload
        let payloadName = (userInfo["name"] as? String) 
                      ?? (userInfo["user_nameKey"] as? String) 
                      ?? "Unknown Caller"
        let payloadPhoto = (userInfo["photo"] as? String) ?? ""
        let roomId = (userInfo["roomId"] as? String) ?? ""
        let receiverId = (userInfo["receiverId"] as? String) ?? ""
        let receiverPhone = (userInfo["phone"] as? String) ?? ""
        let bodyKey = (userInfo["bodyKey"] as? String) ?? ""
        let payloadSenderPhone = (userInfo["senderPhone"] as? String) ?? ""
        // Caller's UID (the person calling us)
        var callerUid = (userInfo["uid"] as? String)
                     ?? (userInfo["incoming"] as? String)
                     ?? ""
        
        // Detect missing caller UID (Android VoIP push doesn't include uid/incoming).
        // When callerUid is empty or equals receiverId (our own UID), try to identify
        // the real caller by their photo URL from cached contacts.
        let myUid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        let callerUidMissing = callerUid.isEmpty || callerUid == receiverId || callerUid == myUid
        
        var callerName = payloadName
        var callerPhoto = payloadPhoto
        var callerPhone = payloadSenderPhone
        
        if callerUidMissing {
            NSLog("📞 [VoIP] ⚠️ Caller UID missing in payload — resolving by photo URL")
            // Try RecentCallContactStore first (UserDefaults, fast)
            if let photoMatch = RecentCallContactStore.shared.getContactByPhoto(payloadPhoto) {
                callerUid = photoMatch.friendId
                if !photoMatch.fullName.isEmpty { callerName = photoMatch.fullName }
                if !photoMatch.mobileNo.isEmpty { callerPhone = photoMatch.mobileNo }
                NSLog("📞 [VoIP] ✅ Resolved caller from RecentCallContactStore: uid=\(callerUid), name=\(callerName), phone=\(callerPhone)")
            }
            // Fallback: try CallCacheManager (SQLite contact list cache)
            else if let cachedContact = CallCacheManager.shared.fetchContactByPhoto(payloadPhoto) {
                callerUid = cachedContact.uid
                callerName = cachedContact.fullName
                callerPhone = cachedContact.mobileNo
                callerPhoto = cachedContact.photo
                NSLog("📞 [VoIP] ✅ Resolved caller from CallCacheManager: uid=\(callerUid), name=\(callerName), phone=\(callerPhone)")
            } else {
                // Last resort: use receiverId (will be wrong but prevents crash)
                if callerUid.isEmpty { callerUid = receiverId }
                NSLog("📞 [VoIP] ⚠️ Could not resolve caller — using fallback uid=\(callerUid)")
            }
        } else {
            // Normal path: uid was in payload, resolve name/photo from cache
            let savedContact = RecentCallContactStore.shared.getContact(for: callerUid)
            if let saved = savedContact {
                if !saved.fullName.isEmpty { callerName = saved.fullName }
                if !saved.photo.isEmpty { callerPhoto = saved.photo }
                if !saved.mobileNo.isEmpty { callerPhone = saved.mobileNo }
            }
        }
        
        // Look up local contact name from iOS Contacts by phone number (like WhatsApp)
        if !callerPhone.isEmpty, let localName = LocalContactResolver.shared.resolveLocalName(for: callerPhone) {
            NSLog("📇 [VoIP] Local contact name: \(localName) (phone: \(callerPhone))")
            callerName = localName
        }
        
        CallLogger.log("Caller: \(callerName), Room: \(roomId), BodyKey: \(bodyKey)", category: .voip)
        NSLog("📞 [VoIP] Extracted Data:")
        NSLog("📞 [VoIP]   Caller UID: \(callerUid) (missing=\(callerUidMissing))")
        NSLog("📞 [VoIP]   Caller Name: \(callerName) (payload: \(payloadName))")
        NSLog("📞 [VoIP]   Caller Phone: \(callerPhone.isEmpty ? "(none)" : callerPhone)")
        NSLog("📞 [VoIP]   Room ID: \(roomId)")
        NSLog("📞 [VoIP]   Receiver ID: \(receiverId)")
        NSLog("📞 [VoIP]   Body Key: '\(bodyKey)'")
        
        print("📞 [VoIP] Call from: \(callerName)")
        print("📞 [VoIP] Room: \(roomId)")
        print("📞 [VoIP] Body Key: '\(bodyKey)'")
        
        // Validate required data
        guard !roomId.isEmpty else {
            NSLog("❌ [VoIP] ERROR: Missing roomId in VoIP push payload")
            NSLog("❌ [VoIP] Cannot process call without roomId")
            print("❌ [VoIP] Missing roomId!")
            completion()
            return
        }
        
        // Determine if voice or video call
        // Check specifically for "video" in bodyKey
        // Voice call: "Incoming voice call"
        // Video call: "Incoming video call"
        let isVideoCall = bodyKey.lowercased().contains("video")
        let callType = isVideoCall ? "VIDEO" : "VOICE"
        CallLogger.log("Detected Call Type: \(callType) (bodyKey='\(bodyKey)')", category: .voip)
        NSLog("📞 [VoIP] Body Key: '\(bodyKey)' → Detected Call Type: \(callType)")
        print("📞 [VoIP] Call Type: \(callType)")
        
        // Check toggle state from shared App Group UserDefaults
        let sharedDefaults = UserDefaults(suiteName: "group.com.enclosure.data")
        let isVoiceCallEnabled = sharedDefaults?.object(forKey: "voiceRadioKey") as? Bool ?? true
        let isVideoCallEnabled = sharedDefaults?.object(forKey: "videoRadioKey") as? Bool ?? true
        
        // Turned off in the profile: the server normally sends no such push (server/php-calls). If one still comes,
        // iOS requires every VoIP push to be shown to CallKit (else it stops delivering them), so report it and
        // end it at once instead of dropping it.
        if (!isVideoCall && !isVoiceCallEnabled) || (isVideoCall && !isVideoCallEnabled) {
            NSLog("🔇 [VoIP] \(isVideoCall ? "Video" : "Voice") call turned off: reported to CallKit and ended")
            CallKitManager.shared.reportRejectedCall { completion() }
            return
        }

        registerIncomingCallContext(roomId: roomId, callerName: callerName, callerPhoto: callerPhoto, isVideoCall: isVideoCall, callerUid: callerUid)

        // Persist caller info for callback from native Phone app Recents.
        // Use callerUid (the caller's UID) as friendId so we can look them up later.
        // fToken/voipToken/deviceType are unavailable here — they'll be populated
        // when call logs are loaded later via merge.
        RecentCallContactStore.shared.saveFromOutgoingCall(
            friendId: callerUid,
            fullName: callerName,
            photo: callerPhoto,
            fToken: "",
            voipToken: "",
            deviceType: "",
            mobileNo: callerPhone,
            isVideoCall: isVideoCall
        )

        // Start observing for caller-cancel signal (Android parity)
        // Voice: removeCallNotification/<myUid>/<pushKey>
        // Video: removeVideoCallNotification/<myUid>/<pushKey>
        if isVideoCall {
            startObservingRemoveVideoCallNotification(roomId: roomId)
        } else {
            startObservingRemoveCallNotification(roomId: roomId)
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
                CallLogger.success("Pre-configured audio: PlayAndRecord + voiceChat", category: .audio)
                NSLog("✅ [VoIP] Pre-configured audio session for voice call")
            } catch {
                CallLogger.error("Audio pre-config failed: \(error.localizedDescription)", category: .audio)
                NSLog("⚠️ [VoIP] Audio pre-config failed: \(error.localizedDescription)")
            }
        }
        
        CallLogger.log("Reporting \(callType) call to CallKit NOW...", category: .voip)
        NSLog("📞 [VoIP] Reporting call to CallKit NOW...")
        print("📞 [VoIP] Triggering CallKit...")
        
        // Report to CallKit IMMEDIATELY
        // This will show the CallKit full-screen UI instantly, even in background!
        CallKitManager.shared.reportIncomingCall(
            callerName: callerName,
            callerPhoto: callerPhoto,
            roomId: roomId,
            callerUid: callerUid,
            callerPhone: callerPhone,
            receiverId: receiverId,
            receiverPhone: receiverPhone,
            isVideoCall: isVideoCall
        ) { error, callUUID in
            if let error = error {
                CallLogger.error("CallKit Error: \(error.localizedDescription)", category: .voip)
                NSLog("❌ [VoIP] CallKit Error: \(error.localizedDescription)")
                print("❌ [VoIP] CallKit error: \(error.localizedDescription)")
            } else {
                CallLogger.success("CallKit call reported! Caller=\(callerName), Room=\(roomId)", category: .voip)
                NSLog("✅✅✅ [VoIP] CallKit call reported successfully!")
                NSLog("✅ [VoIP] User should now see full-screen CallKit UI")
                NSLog("✅ [VoIP] This works in FOREGROUND, BACKGROUND, and LOCK SCREEN!")
                NSLog("✅ [VoIP] Video button visible - tap it to trigger unlock")
                print("✅✅✅ [VoIP] CallKit triggered successfully!")
            }
            
            // CRITICAL: Must call completion handler
            // iOS will terminate app if not called within 30 seconds
            completion()
        }
        
        // Set up answer callback
        callAnswered = false
        CallKitManager.shared.onAnswerCall = { roomId, receiverId, receiverPhone, isVideoCall in
            NSLog("📞📞📞 [VoIP] ========================================")
            NSLog("📞 [VoIP] User ANSWERED call!")
            NSLog("📞 [VoIP] Room: \(roomId)")
            NSLog("📞 [VoIP] App State: \(UIApplication.shared.applicationState.rawValue) (0=active, 1=inactive, 2=background)")
            NSLog("📞 [VoIP] ========================================")
            print("📞📞📞 [VoIP] CALL ANSWERED!")
            print("📞 [VoIP] Room: \(roomId)")

            self.callAnswered = true

            // Stop observing cancel signal once user answered
            self.stopObservingRemoveCallNotification()
            self.clearIncomingCallContext(roomId: roomId)

            // Start WebRTC session IMMEDIATELY for BOTH voice and video calls.
            // Audio/video connects in background BEFORE UI appears (like WhatsApp).
            // Call screens will attach to the already-running session.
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
            
            // Request app to come to foreground if on lock screen
            // This will prompt iOS to show unlock (Face ID/Touch ID/Passcode)
            let appState = UIApplication.shared.applicationState
            
            if appState == .background || appState == .inactive {
                NSLog("🔓 [VoIP] Lock screen detected - requesting app activation")
                print("🔓 [VoIP] Requesting unlock prompt...")
                
                // Request the app to come to foreground
                // iOS will show Face ID/Touch ID prompt naturally
                // hasVideo = true in CallKit will also trigger unlock
                DispatchQueue.main.async {
                    if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
                        NSLog("🔓 [VoIP] Requesting scene activation for unlock")
                        UIApplication.shared.requestSceneSessionActivation(
                            scene.session,
                            userActivity: nil,
                            options: nil,
                            errorHandler: { error in
                                NSLog("⚠️ [VoIP] Scene activation error: \(error.localizedDescription)")
                                NSLog("✅ [VoIP] Fallback: hasVideo=true will trigger unlock")
                            }
                        )
                    } else {
                        NSLog("✅ [VoIP] No multi-scene support - hasVideo=true will trigger unlock")
                    }
                }
            }
            
            // Minimal delay to let iOS prepare for unlock/foreground transition
            let delay: TimeInterval = (appState == .background || appState == .inactive) ? 0.5 : 0.1
            
            NSLog("📞 [VoIP] Posting call notification (delay: \(delay)s)")
            
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                NSLog("📞📞📞 [VoIP] ⏰ DELAY COMPLETE - Posting notification NOW")
                print("📞📞📞 [VoIP] ⏰ Posting AnswerIncomingCall notification")
                
                let callData: [String: String] = [
                    "roomId": roomId,
                    "receiverId": receiverId,
                    "receiverPhone": receiverPhone,
                    "callerName": callerName,
                    "callerPhoto": callerPhoto,
                    "isVideoCall": isVideoCall ? "1" : "0"
                ]
                
                NSLog("📞 [VoIP] Call Data: \(callData)")
                NSLog("📞 [VoIP] Posting AnswerIncomingCall notification NOW")
                
                NotificationCenter.default.post(
                    name: NSNotification.Name("AnswerIncomingCall"),
                    object: nil,
                    userInfo: callData
                )
                
                NSLog("✅ [VoIP] AnswerIncomingCall notification posted!")
                print("✅ [VoIP] Notification posted - MainActivityOld should receive it")
                
                // Stop observing removeCallNotification once user answers the call
                self.stopObservingRemoveCallNotification()
            }
        }
        
        // Set up decline callback
        CallKitManager.shared.onDeclineCall = { roomId in
            NSLog("📞 [VoIP] User DECLINED call - Room: \(roomId)")
            print("📞 [VoIP] Call declined!")

            // Stop observing cancel signal once user declined
            self.stopObservingRemoveCallNotification()
            self.clearIncomingCallContext(roomId: roomId)
            
            // TODO: Notify your backend that call was declined
            // Example: sendCallDeclinedToBackend(roomId: roomId)
        }
    }

    func startObservingRemoveCallNotification(roomId: String) {
        startObservingCancelSignal(rootNode: "removeCallNotification", roomId: roomId)
    }

    func startObservingRemoveVideoCallNotification(roomId: String) {
        startObservingCancelSignal(rootNode: "removeVideoCallNotification", roomId: roomId)
    }

    private func startObservingCancelSignal(rootNode: String, roomId: String) {
        stopObservingRemoveCallNotification()
        // #16h-2: the caller's cancel comes through the realtime inbox (was Firebase {rootNode})
        let video = rootNode == "removeVideoCallNotification"
        NSLog("📞 [VoIP] Waiting for cancel (video=\(video)) for room=\(roomId)")
        cancelSignalToken = CallSignals.once(type: CallSignals.cancel, video: video, from: nil, roomId: roomId) {
            self.cancelSignalToken = nil
            NSLog("📞 [VoIP] cancel RECEIVED for room=\(roomId)")
            // If call was already answered, ignore this cancel signal.
            // The active call session manages its own lifecycle via JS endCall.
            if self.callAnswered {
                NSLog("📞 [VoIP] \(rootNode) IGNORED - call already answered, session manages lifecycle")
                return
            }

            NSLog("📞 [VoIP] \(rootNode) - dismissing CallKit/UI (call not yet answered)")

            // End active CallKit call (if exists)
            if let uuid = CallKitManager.shared.getCallUUID(for: roomId) {
                CallKitManager.shared.endCall(uuid: uuid, reason: .remoteEnded)
            }

            // Notify SwiftUI to dismiss call UI if it was opened
            NotificationCenter.default.post(
                name: NSNotification.Name("IncomingCallCancelled"),
                object: nil,
                userInfo: ["roomId": roomId]
            )

            // Android parity: show missed-call notification when caller cancels while still ringing
            self.showMissedCallNotificationIfPossible(roomId: roomId)
            // and write it in the server call log (calling_flag 2), as Android does
            if let ctx = self.pendingCallContextByRoomId[roomId.trimmingCharacters(in: .whitespacesAndNewlines)], !ctx.callerUid.isEmpty {
                CallEvents.logToServer(otherUid: ctx.callerUid, video: ctx.isVideoCall, flag: "2")
            }
            self.clearIncomingCallContext(roomId: roomId)

            // Stop observing after first cancellation
            self.stopObservingRemoveCallNotification()
                }
        // Enclosure Web: answered or declined in a linked browser -> stop ringing here, no missed call
        answeredSignalToken = CallSignals.once(type: CallSignals.answered, video: video, from: nil, roomId: roomId) {
            self.answeredSignalToken = nil
            if self.callAnswered { return }
            NSLog("📞 [VoIP] answered on another device for room=\(roomId)")
            if let uuid = CallKitManager.shared.getCallUUID(for: roomId) {
                CallKitManager.shared.endCall(uuid: uuid, reason: .answeredElsewhere)
            }
            NotificationCenter.default.post(name: NSNotification.Name("IncomingCallCancelled"), object: nil, userInfo: ["roomId": roomId])
            self.clearIncomingCallContext(roomId: roomId)
            self.stopObservingRemoveCallNotification()
        }
    }

    func stopObservingRemoveCallNotification() {
        CallSignals.stop(cancelSignalToken)
        cancelSignalToken = nil
        CallSignals.stop(answeredSignalToken)
        answeredSignalToken = nil
    }
    
    /// Called when VoIP token is invalidated (rare)
    func pushRegistry(_ registry: PKPushRegistry, 
                     didInvalidatePushTokenFor type: PKPushType) {
        NSLog("⚠️ [VoIP] ========================================")
        NSLog("⚠️ [VoIP] VoIP Push token INVALIDATED!")
        NSLog("⚠️ [VoIP] Type: \(type)")
        NSLog("⚠️ [VoIP] This is rare - usually happens on app reinstall")
        NSLog("⚠️ [VoIP] Will receive new token shortly")
        NSLog("⚠️ [VoIP] ========================================")
        
        print("⚠️ [VoIP] Token invalidated")
        
        voipToken = nil
        UserDefaults.standard.removeObject(forKey: "voipPushToken")
        UserDefaults.standard.synchronize()
    }
}

// MARK: - Backend Integration Helper
extension VoIPPushManager {
    
    /// Send the current VoIP token to the backend so it can deliver APNs VoIP pushes for
    /// incoming call notifications (iOS → iOS CallKit).
    /// Called automatically whenever PushKit provides a new or refreshed token.
    func sendVoIPTokenToBackend() {
        guard let token = voipToken, !token.isEmpty else {
            NSLog("⚠️ [VoIP] sendVoIPTokenToBackend: no token available yet")
            return
        }

        // Require a logged-in user
        let uid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        let fToken = UserDefaults.standard.string(forKey: Constant.FCM_TOKEN) ?? ""
        guard !uid.isEmpty else {
            NSLog("⚠️ [VoIP] sendVoIPTokenToBackend: uid missing — will retry on next token refresh or login")
            return
        }

        NSLog("📤 [VoIP] Sending VoIP token to backend for uid=\(uid)...")
        NSLog("📤 [VoIP] Token prefix: \(token.prefix(20))...")

        guard let url = URL(string: Constant.baseURL + "update_voip_token") else {
            NSLog("❌ [VoIP] Invalid backend URL for update_voip_token")
            return
        }

        var request = URLRequest(url: url)
        request.addEnclosureSession()
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        // Form-encoded body matching backend verify_mobile_otp pattern
        let bodyString = "uid=\(uid)&voip_token=\(token)&f_token=\(fToken)"
        request.httpBody = bodyString.data(using: .utf8)

        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error = error {
                NSLog("❌ [VoIP] Failed to send VoIP token: \(error.localizedDescription)")
                return
            }
            if let httpResponse = response as? HTTPURLResponse {
                NSLog("📤 [VoIP] Backend response HTTP \(httpResponse.statusCode)")
            }
            if let data = data, let body = String(data: data, encoding: .utf8) {
                NSLog("📤 [VoIP] Backend response body: \(body)")
            }
            NSLog("✅ [VoIP] VoIP token sent to backend successfully")
        }.resume()
    }
}
