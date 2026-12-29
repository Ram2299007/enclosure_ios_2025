#if !targetEnvironment(simulator)
import Foundation
import AVFoundation
import AudioToolbox
import UIKit
import WebRTC
import os.log

// MARK: - NativeVoiceCallSession
/// Replaces WKWebView-based VoiceCallSession with fully native WebRTC.
/// - Full AVAudioSession control → earpiece works correctly
/// - No WKWebView, no PeerJS, no JavaScript
/// - Same Firebase signaling structure (Android compatible)
final class NativeVoiceCallSession: ObservableObject {

    // MARK: - Published State
    @Published var shouldDismiss = false
    @Published var isCallConnected = false
    @Published var isMuted: Bool
    @Published var isSpeakerOn: Bool = false
    @Published var callerName: String = ""
    @Published var callerPhoto: String = ""
    @Published var callDuration: TimeInterval = 0
    @Published var isBluetoothAvailable: Bool = false

    /// Whether this device initiated the call (true = outgoing, false = incoming)
    var isSender: Bool { payload.isSender }

    /// Exposed for AddMemberSheet
    var roomIdForAddMember: String { roomId }
    var receiverIdForAddMember: String { payload.receiverId }

    // MARK: - Private
    private let payload: VoiceCallPayload
    private let roomId: String
    private let myUid: String
    private let myName: String
    private let myPhoto: String
    private let myPeerId: String  // UUID used as peer ID in Firebase

    private var webRTCManager: NativeWebRTCManager?
    private var signalingService: CallSignalingService?

    private let audioSession = AVAudioSession.sharedInstance()
    private var routeChangeObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var proximityObserver: NSObjectProtocol?
    private var callKitAudioReadyObserver: NSObjectProtocol?
    private var earpieceMonitorTimer: Timer?
    private var callTimer: Timer?
    private var ringtonePlayer: AVAudioPlayer?

    private var hasStarted = false
    private var isCallEnded = false
    private var peerSeen = false   // someone else has been in the room
    fileprivate var movedToGroup = false   // #19
    private var removeCallNotificationSent = false
    private(set) var callKitUUID: UUID?  // Track our CallKit call (outgoing or incoming)
    private var callKitEndObserver: NSObjectProtocol?

    private var reconnectAttempts = 0
    private let maxReconnectAttempts = 6   // x 5 s = 30 s to recover after a network drop
    private var reconnectTimer: Timer?
    private var disconnectedPeerId: String?  // Track which peer disconnected for ICE restart

    // MARK: - Init
    init(payload: VoiceCallPayload) {
        self.payload = payload
        self.roomId = payload.roomId ?? NativeVoiceCallSession.generateRoomId()
        self.myUid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        self.myName = UserDefaults.standard.string(forKey: Constant.full_name) ?? "Me"
        self.myPhoto = UserDefaults.standard.string(forKey: Constant.profilePic) ?? ""
        self.myPeerId = UUID().uuidString
        self.isMuted = UserDefaults.standard.bool(forKey: "voice_call_muted")

        // Pre-fill caller info from payload
        self.callerName = payload.receiverName
        self.callerPhoto = payload.receiverPhoto

        // For incoming calls: grab the CallKit UUID that was already reported
        if !payload.isSender, let rId = payload.roomId {
            self.callKitUUID = CallKitManager.shared.getCallUUID(for: rId)
        }

        CallLogger.log("Init — room: \(roomId), myPeerId: \(myPeerId), isSender: \(payload.isSender), callKitUUID: \(callKitUUID?.uuidString ?? "nil")", category: .session)
        NSLog("✅ [NativeSession] Init — room: \(roomId), myPeerId: \(myPeerId), isSender: \(payload.isSender), callKitUUID: \(callKitUUID?.uuidString ?? "nil")")
    }

    // MARK: - Start

    private var declineToken: NSObjectProtocol?   // #16h-2: callee's decline through the realtime inbox

    private func listenForDecline() {
        guard payload.isSender else { return }
        // Enclosure Web: the callee's linked browsers ring too (the server gives "ring" only to them)
        CallSignals.send(to: payload.receiverId, type: CallSignals.ring, video: false, roomId: roomId)
        CallSignals.stop(declineToken)
        declineToken = CallSignals.once(type: CallSignals.decline, video: false,
                                        from: payload.receiverId, roomId: roomId) { [weak self] in
            guard let self = self, !self.isCallConnected, !self.isCallEnded else { return }
            // Taken on another of their devices (e.g. Enclosure Web answered while their phone was
            // declined): they are in the room, so this decline does not end the call.
            if self.peerSeen { NSLog("📞 [NativeSession] Decline ignored: the callee is already in the call"); return }
            NSLog("📞 [NativeSession] Callee declined")
            self.endCall()
        }
    }

    func start() {
        // Answered after the caller already hung up: they are not in the room and never come. End
        // instead of staying on "Connecting..." (the caller joins before ringing, so 15 s is plenty).
        if !payload.isSender {
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
                guard let self = self, !self.isCallEnded, !self.isCallConnected, !self.peerSeen else { return }
                NSLog("📞 [Session] Nobody in room \(self.roomId): the caller already left")
                self.endCall()
            }
        }
        listenForDecline()
        guard !hasStarted else {
            NSLog("⚠️ [NativeSession] start() already called")
            return
        }
        hasStarted = true
        // server call log, as Android's call screen does when it opens: 0 = I call, 1 = I answered
        CallEvents.logToServer(otherUid: payload.receiverId, video: false, flag: payload.isSender ? "0" : "1")

        if payload.isSender {
            // Outgoing call: start CallKit for Dynamic Island / green status bar
            startOutgoingCallKit()
            proceedWithStart()
        } else {
            // Incoming call: proceed immediately with WebRTC setup.
            // Audio activation is deferred until CallKit's didActivate fires.
            CallLogger.log("Incoming — setting up WebRTC, audio deferred to didActivate", category: .session)
            NSLog("📞 [NativeSession] Incoming — setting up WebRTC immediately, audio deferred to didActivate")
            proceedWithStart()
        }
    }

    // MARK: - Outgoing CallKit

    private func startOutgoingCallKit() {
        let displayName = payload.receiverName.isEmpty ? "Voice Call" : payload.receiverName
        let uuid = CallKitManager.shared.startOutgoingCall(
            callerName: displayName,
            roomId: roomId,
            receiverId: payload.receiverId
        )
        callKitUUID = uuid
        NSLog("📞 [NativeSession] Started outgoing CallKit call: \(uuid)")
    }

    private func proceedWithStart() {
        setupWebRTC()
        setupSignaling()
        startObservingAudio()
        observeCallKitEnd()

        if payload.isSender {
            configureAudioForOutgoing()
            // Bridge audio session to WebRTC for mic capture
            webRTCManager?.activateAudioSession()
            // Ringtone is started after CallKit didActivate (in activateWebRTCAudio)
            // Starting here gets killed when didActivate reconfigures audio session
            enableProximitySensor()
        } else {
            // Incoming call: CallKit owns the audio session.
            // We MUST wait for didActivate before activating WebRTC audio.
            // Activating before didActivate causes AURemoteIO format errors (no mic in background).
            if CallKitManager.shared.isAudioSessionReady {
                CallLogger.success("CallKit audio already active — activating WebRTC audio now", category: .audio)
                NSLog("✅ [NativeSession] CallKit audio already active — activating WebRTC audio now")
                webRTCManager?.activateAudioSession()
            } else {
                NSLog("📞 [NativeSession] Deferring WebRTC audio until CallKit didActivate...")
                callKitAudioReadyObserver = NotificationCenter.default.addObserver(
                    forName: NSNotification.Name("CallKitAudioSessionReady"),
                    object: nil, queue: .main
                ) { [weak self] _ in
                    guard let self = self else { return }
                    CallLogger.success("CallKit didActivate fired — activating WebRTC audio now", category: .audio)
                    NSLog("✅ [NativeSession] CallKit didActivate fired — activating WebRTC audio now")
                    self.webRTCManager?.activateAudioSession()
                    if let obs = self.callKitAudioReadyObserver {
                        NotificationCenter.default.removeObserver(obs)
                        self.callKitAudioReadyObserver = nil
                    }
                }
                // Fallback: If didActivate still hasn't fired after 3s (cold start edge case),
                // force-activate audio anyway. Better late mic than no mic.
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                    guard let self = self, !self.isCallEnded else { return }
                    if self.callKitAudioReadyObserver != nil {
                        CallLogger.log("Audio fallback timer — force-activating WebRTC audio", category: .audio)
                        NSLog("⚠️ [NativeSession] Audio fallback timer — force-activating WebRTC audio")
                        self.webRTCManager?.activateAudioSession()
                        if let obs = self.callKitAudioReadyObserver {
                            NotificationCenter.default.removeObserver(obs)
                            self.callKitAudioReadyObserver = nil
                        }
                    }
                }
            }
        }
    }

    // MARK: - WebRTC Setup

    private func setupWebRTC() {
        let manager = NativeWebRTCManager()
        manager.delegate = self
        manager.createLocalAudioTrack()
        self.webRTCManager = manager
        CallLogger.success("WebRTC manager ready", category: .webrtc)
        NSLog("✅ [NativeSession] WebRTC manager ready")
    }

    // MARK: - Signaling Setup

    private func setupSignaling() {
        let service = CallSignalingService(
            roomId: roomId,
            myPeerId: myPeerId,
            myName: myName,
            myPhoto: myPhoto
        )
        service.delegate = self
        service.start()
        self.signalingService = service
        NSLog("✅ [NativeSession] Signaling service started")

        // Outgoing call: send offer signal to room so receiver knows to call us
        // (Receiver's signalingService peerJoined will trigger createOffer)
        if payload.isSender {
            NSLog("📞 [NativeSession] Outgoing — waiting for receiver to join room")
        }
    }

    // MARK: - Audio Configuration

    /// Called from ActiveCallManager when CallKit didActivate fires.
    /// Activates the RTCAudioSession so WebRTC can capture mic audio.
    func activateWebRTCAudio() {
        guard let mgr = webRTCManager else {
            NSLog("⚠️ [NativeSession] activateWebRTCAudio called but webRTCManager is nil")
            return
        }
        mgr.activateAudioSession()
        NSLog("✅ [NativeSession] WebRTC audio activated via CallKit didActivate")
        // Clean up observer if it was still registered
        if let obs = callKitAudioReadyObserver {
            NotificationCenter.default.removeObserver(obs)
            callKitAudioReadyObserver = nil
        }
        // OUTGOING CALL: Start ringtone after didActivate.
        // AVAudioPlayer must be created AFTER didActivate reconfigures the audio session,
        // otherwise it gets killed. Only start once — skip if already playing.
        if payload.isSender && !isCallConnected && !(ringtonePlayer?.isPlaying ?? false) {
            NSLog("🔔 [NativeSession] Starting ringtone after didActivate")
            startRingtone()
        }
    }

    private func configureAudioForOutgoing() {
        webRTCManager?.configureAudioSession(useEarpiece: true)
        NSLog("✅ [NativeSession] Audio configured for outgoing call (earpiece)")
    }

    func setAudioOutput(speaker: Bool) {
        isSpeakerOn = speaker
        webRTCManager?.setAudioOutput(speaker: speaker)
        NSLog("🔊 [NativeSession] Speaker: \(speaker)")
    }

    // MARK: - Mute

    func setMuted(_ muted: Bool, fromCallKit: Bool = false) {
        isMuted = muted
        webRTCManager?.setMuted(muted)
        UserDefaults.standard.set(muted, forKey: "voice_call_muted")
        // Only sync to CallKit if this mute was triggered by the APP UI.
        // If it came FROM CallKit, don't report back — that causes an infinite loop:
        // setMuted → reportMuteState → CXSetMutedCallAction → setMutedFromCallKit → setMuted → ...
        if !fromCallKit, let uuid = callKitUUID {
            CallKitManager.shared.reportMuteState(uuid: uuid, muted: muted)
        }
    }

    // MARK: - Call Timer

    private func startCallTimer() {
        callTimer?.invalidate()
        callTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.callDuration += 1
        }
    }

    // MARK: - Ringtone

    private func startRingtone() {
        guard payload.isSender else { return }
        // Stop any existing player before (re)starting
        ringtonePlayer?.stop()
        ringtonePlayer = nil
        if let url = Bundle.main.url(forResource: "ringtone", withExtension: "mp3") {
            do {
                ringtonePlayer = try AVAudioPlayer(contentsOf: url)
                ringtonePlayer?.numberOfLoops = -1
                ringtonePlayer?.volume = 1.0
                ringtonePlayer?.prepareToPlay()
                // Play through earpiece (not speaker) — like WhatsApp outgoing call
                try audioSession.overrideOutputAudioPort(.none)
                ringtonePlayer?.play()
                NSLog("🔔 [NativeSession] Ringtone started (isPlaying=\(ringtonePlayer?.isPlaying ?? false))")
            } catch {
                NSLog("❌ [NativeSession] Failed to start ringtone: \(error.localizedDescription)")
            }
        } else {
            NSLog("❌ [NativeSession] ringtone.mp3 not found in bundle")
        }
    }

    private func stopRingtone() {
        ringtonePlayer?.stop()
        ringtonePlayer = nil
    }

    // MARK: - Proximity Sensor

    private func enableProximitySensor() {
        UIDevice.current.isProximityMonitoringEnabled = true
        proximityObserver = NotificationCenter.default.addObserver(
            forName: UIDevice.proximityStateDidChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            let near = UIDevice.current.proximityState
            if !self.isSpeakerOn {
                self.webRTCManager?.setAudioOutput(speaker: !near)
            }
        }
    }

    private func disableProximitySensor() {
        UIDevice.current.isProximityMonitoringEnabled = false
        if let obs = proximityObserver {
            NotificationCenter.default.removeObserver(obs)
            proximityObserver = nil
        }
    }

    // MARK: - Audio Interruption / Route Observers

    private func startObservingAudio() {
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil, queue: .main
        ) { [weak self] notification in
            guard let self = self else { return }
            let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
            let route = self.audioSession.currentRoute
            let outputs = route.outputs.map { $0.portType.rawValue }
            NSLog("🔊 [NativeSession] Route changed (reason: \(reason)). Outputs: \(outputs)")
            // CallKit manages earpiece routing — no manual override needed
        }

        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil, queue: .main
        ) { [weak self] notification in
            guard let self = self else { return }
            let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt ?? 0
            if type == AVAudioSession.InterruptionType.ended.rawValue {
                NSLog("🔊 [NativeSession] Audio interruption ended — reactivating")
                try? self.audioSession.setActive(true)
            }
        }
    }

    private func stopObservingAudio() {
        if let obs = routeChangeObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = interruptionObserver { NotificationCenter.default.removeObserver(obs) }
        routeChangeObserver = nil
        interruptionObserver = nil
    }

    // MARK: - CallKit End Observer

    private func observeCallKitEnd() {
        callKitEndObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("CallKitEndedCall"),
            object: nil, queue: .main
        ) { [weak self] notification in
            guard let self = self else { return }
            let notifRoom = notification.userInfo?["roomId"] as? String ?? ""
            if notifRoom == self.roomId {
                NSLog("📞 [NativeSession] CallKit ended call from Dynamic Island/UI")
                if !self.isCallEnded {
                    self.endCall()
                }
            }
        }
    }

    // MARK: - Call Connected

    private func onCallConnected() {
        guard !isCallConnected else { return }
        reconnectAttempts = 0  // Reset reconnect counter on successful connection
        reconnectTimer?.invalidate()
        reconnectTimer = nil

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.isCallConnected = true
            CallEvents.record(otherUid: self.payload.receiverId, roomId: self.roomId, video: false,
                              outgoing: self.payload.isSender, state: .ongoing, seconds: 0)
            self.stopRingtone()
            self.startCallTimer()
            self.enableProximitySensor()
            NSLog("✅✅✅ [NativeSession] CALL CONNECTED!")
        }

        // For outgoing calls: report connected to CallKit (updates Dynamic Island)
        if payload.isSender, let uuid = callKitUUID {
            CallKitManager.shared.reportCallConnected(uuid: uuid)
            NSLog("📞 [NativeSession] Reported outgoing call connected to CallKit")
        }

        // For incoming calls: keep CallKit ACTIVE throughout the call.
        // CallKit provides: earpiece routing, Dynamic Island, green status bar, mute sync.
        if !payload.isSender {
            NSLog("📞 [NativeSession] Incoming — CallKit active (WhatsApp-style)")
        }
    }

    // MARK: - End Call

    func endCall() {
        guard !isCallEnded else { return }
        isCallEnded = true
        CallSignals.stop(declineToken)
        NSLog("📞 [NativeSession] Ending call — dismissing UI immediately")

        // 1. Dismiss UI FIRST for instant feedback
        DispatchQueue.main.async { [weak self] in
            self?.shouldDismiss = true
        }

        // 2. Send end signal to remote peer
        signalingService?.sendEndCall()

        // 3. End CallKit call IMMEDIATELY (before cleanup) for fast UI dismiss
        if let uuid = callKitUUID ?? CallKitManager.shared.getCallUUID(for: roomId) {
            CallKitManager.shared.endCall(uuid: uuid, reason: .remoteEnded)
            NSLog("📞 [NativeSession] CallKit call ended: \(uuid)")
        }

        // 4. Cleanup async — don't block the UI dismiss
        DispatchQueue.main.async { [weak self] in
            self?.performCleanup(removeRoom: true)
        }
    }

    private var callRecorded = false

    /// The call in the chat with this person (CallEvents): its length or "No answer".
    fileprivate func recordCallInChat() {
        guard !callRecorded else { return }
        callRecorded = true
        let state: CallEvents.State = isCallConnected ? .answered : (payload.isSender ? .noAnswer : .answered)
        CallEvents.record(otherUid: payload.receiverId, roomId: roomId, video: false,
                          outgoing: payload.isSender, state: state, seconds: Int(callDuration))
    }

    fileprivate func performCleanup(removeRoom: Bool) {
        recordCallInChat()
        // Send removeCallNotification for missed calls (sender, not connected).
        // Must be here (not just in stop()) because user may have pressed back
        // and the call screen's onDisappear won't fire stop().
        if isCallEnded && payload.isSender && !isCallConnected {
            sendRemoveCallNotificationIfNeeded()
        }
        callTimer?.invalidate()
        callTimer = nil
        reconnectTimer?.invalidate()
        reconnectTimer = nil
        stopRingtone()
        stopObservingAudio()
        disableProximitySensor()
        earpieceMonitorTimer?.invalidate()
        earpieceMonitorTimer = nil

        if let obs = callKitAudioReadyObserver {
            NotificationCenter.default.removeObserver(obs)
            callKitAudioReadyObserver = nil
        }

        webRTCManager?.deactivateAudioSession()
        webRTCManager?.stopAll()
        webRTCManager = nil

        signalingService?.stop(removeRoom: removeRoom)
        signalingService = nil

        // CallKit call is already ended in endCall() before cleanup.
        // Only end here if cleanup is called from stop() without endCall().
        if !isCallEnded, let uuid = callKitUUID ?? CallKitManager.shared.getCallUUID(for: roomId) {
            CallKitManager.shared.endCall(uuid: uuid, reason: .remoteEnded)
            NSLog("📞 [NativeSession] Ended CallKit call from cleanup: \(uuid)")
        }
        callKitUUID = nil

        // Remove CallKit end observer
        if let obs = callKitEndObserver {
            NotificationCenter.default.removeObserver(obs)
            callKitEndObserver = nil
        }

        // Clear from ActiveCallManager
        ActiveCallManager.shared.clearSession()

        NSLog("🔴 [NativeSession] Cleanup complete")
    }

    // MARK: - Notifications (for outgoing call — send removeCall when ending)

    private func sendRemoveCallNotificationIfNeeded() {
        NSLog("📞 [NativeSession] removeCallNotification check: isCallConnected=\(isCallConnected), sent=\(removeCallNotificationSent), isSender=\(payload.isSender)")
        guard payload.isSender, !removeCallNotificationSent, !isCallConnected else { return }
        removeCallNotificationSent = true
        NSLog("📞 [NativeSession] removeCallNotification — sending (call was NOT connected)")
        // Post notification to Firebase so receiver knows call ended
        // (same as existing VoiceCallSession logic)
        CallSignals.send(to: payload.receiverId, type: CallSignals.cancel, video: false, roomId: roomId)   // #16h-2: through the realtime inbox
        NSLog("📤 [NativeSession] Sent removeCall notification")
    }

    // MARK: - Helpers

    private static func generateRoomId() -> String {
        return "room_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
    }

    func stop() {
        // Only send removeCallNotification if call was NOT connected (missed call).
        // Sending after a connected call leaves stale entries in Firebase,
        // causing the next incoming call to immediately trigger missed call flow.
        if isCallEnded && payload.isSender && !isCallConnected {
            sendRemoveCallNotificationIfNeeded()
        }
        performCleanup(removeRoom: isCallEnded)
    }
}

// MARK: - NativeWebRTCManagerDelegate
extension NativeVoiceCallSession: NativeWebRTCManagerDelegate {

    func webRTCManager(_ manager: NativeWebRTCManager, didGenerateLocalSDP sdp: RTCSessionDescription, forPeer peerId: String) {
        NSLog("📤 [NativeSession] Local SDP generated (\(sdp.type.rawValue)) for peer: \(peerId)")
        switch sdp.type {
        case .offer:
            signalingService?.sendOffer(sdp: sdp, toPeer: peerId)
        case .answer:
            signalingService?.sendAnswer(sdp: sdp, toPeer: peerId)
        default:
            break
        }
    }

    func webRTCManager(_ manager: NativeWebRTCManager, didGenerateICECandidate candidate: RTCIceCandidate, forPeer peerId: String) {
        signalingService?.sendICECandidate(candidate, toPeer: peerId)
    }

    func webRTCManager(_ manager: NativeWebRTCManager, didConnectPeer peerId: String) {
        NSLog("✅ [NativeSession] Peer connected: \(peerId)")
        // Also after a reconnect: stop the restart timer, or it ends a call that has recovered.
        reconnectAttempts = 0
        reconnectTimer?.invalidate()
        reconnectTimer = nil
        onCallConnected()
    }

    func webRTCManager(_ manager: NativeWebRTCManager, didDisconnectPeer peerId: String) {
        NSLog("🔴 [NativeSession] Peer disconnected: \(peerId) (attempt \(reconnectAttempts)/\(maxReconnectAttempts))")
        guard !isCallEnded else { return }
        disconnectedPeerId = peerId
        attemptICERestart(forPeer: peerId)
    }

    /// Attempt ICE restart with retry logic. Called on disconnect and on timeout.
    private func attemptICERestart(forPeer peerId: String) {
        guard !isCallEnded else { return }

        if reconnectAttempts < maxReconnectAttempts {
            reconnectAttempts += 1
            NSLog("🔄 [NativeSession] Attempting ICE restart #\(reconnectAttempts) for: \(peerId)")
            // Only the caller (who made the first offer) sends restart offers; when both sides
            // did, the two offers collided and neither restart finished. The callee answers.
            if payload.isSender {
                webRTCManager?.restartICE(forPeer: peerId)
            }

            // Set a timeout — if not reconnected within 5s, try again or end
            reconnectTimer?.invalidate()
            reconnectTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: false) { [weak self] _ in
                guard let self = self, !self.isCallEnded else { return }
                if self.reconnectAttempts < self.maxReconnectAttempts {
                    NSLog("⏱️ [NativeSession] Reconnect timeout — retrying ICE restart")
                    self.attemptICERestart(forPeer: peerId)
                } else {
                    NSLog("❌ [NativeSession] Max reconnect attempts reached — ending call")
                    DispatchQueue.main.async { self.endCall() }
                }
            }
        } else {
            NSLog("❌ [NativeSession] Max reconnect attempts reached — ending call")
            DispatchQueue.main.async { [weak self] in
                self?.endCall()
            }
        }
    }

    func webRTCManagerDidReceiveRemoteAudio(_ manager: NativeWebRTCManager) {
        NSLog("🔊 [NativeSession] Remote audio received")
    }

    func webRTCManagerCallEnded(_ manager: NativeWebRTCManager) {
        DispatchQueue.main.async { [weak self] in
            self?.endCall()
        }
    }
}

// MARK: - CallSignalingDelegate
// MARK: - #19 Group call: a third person in the room moves everyone to the SFU (WhatsApp style)

extension NativeVoiceCallSession {
    func signalingService(_ service: CallSignalingService, peerList others: [GroupCallPresence.Peer]) -> Bool {
        if movedToGroup { return true }
        guard others.count >= 2, !isCallEnded else { return false }
        moveToGroupCall(others)
        return true
    }

    private func moveToGroupCall(_ others: [GroupCallPresence.Peer]) {
        recordCallInChat()
        movedToGroup = true
        isCallEnded = true            // no endCall / missed-call paths from here on
        NSLog("👥 [NativeVoiceCallSession] \(others.count + 1) people in room: moving to the group call")
        CallSignals.stop(declineToken)
        signalingService?.detach()    // keep our place in the room; the group screen takes it over
        signalingService = nil
        if let uuid = callKitUUID ?? CallKitManager.shared.getCallUUID(for: roomId) {
            CallKitManager.shared.endCall(uuid: uuid, reason: .remoteEnded)
        }
        performCleanup(removeRoom: false)
        shouldDismiss = true
        GroupCallPresenter.start(callRoomId: roomId, myPeerId: myPeerId, video: false, others: others)
    }
}

extension NativeVoiceCallSession: CallSignalingDelegate {

    func signalingService(_ service: CallSignalingService, peerJoined peerId: String, name: String, photo: String) {
        NSLog("👤 [NativeSession] Peer joined: \(peerId) (\(name))")
        DispatchQueue.main.async { [weak self] in self?.peerSeen = true }
        DispatchQueue.main.async { [weak self] in
            // The name I saved for them (shown when the call started) wins over the name they set
            // themselves; theirs only fills in when we had none.
            if let self = self, !name.isEmpty, self.callerName.isEmpty || self.callerName == "Unknown" {
                self.callerName = name
            }
            if !photo.isEmpty && photo != "user.svg" {
                self?.callerPhoto = photo
            }
        }

        // Only sender creates the offer; receiver waits for it via didReceiveOffer.
        // This avoids SDP glare (both sides sending offers simultaneously) which
        // causes failures on iOS GoogleWebRTC 1.0 that doesn't support rollback.
        if payload.isSender {
            NSLog("📞 [NativeSession] Sender — creating offer for: \(peerId)")
            webRTCManager?.createOffer(forPeer: peerId)
        } else {
            NSLog("📹 [NativeSession] Receiver — waiting for offer from: \(peerId)")
            // No fallback offer: the signaling server holds the caller's offer until we get it,
            // and a second offer from our side collided with it (glare; old WebRTC can't roll back).
        }
    }

    func signalingService(_ service: CallSignalingService, didReceiveOffer sdp: String, fromPeer peerId: String) {
        NSLog("📨 [NativeSession] Received offer from: \(peerId)")
        webRTCManager?.handleRemoteOffer(sdp, fromPeer: peerId)
    }

    func signalingService(_ service: CallSignalingService, didReceiveAnswer sdp: String, fromPeer peerId: String) {
        NSLog("📨 [NativeSession] Received answer from: \(peerId)")
        webRTCManager?.handleRemoteAnswer(sdp, fromPeer: peerId)
    }

    func signalingService(_ service: CallSignalingService, didReceiveICECandidate candidate: [String: Any], fromPeer peerId: String) {
        webRTCManager?.handleRemoteICECandidate(candidate, fromPeer: peerId)
    }

    func signalingServicePeerCountDroppedToZero(_ service: CallSignalingService) {
        NSLog("📞 [NativeSession] Peer count 0 — other side ended call")
        if !isCallEnded {
            DispatchQueue.main.async { [weak self] in
                self?.endCall()
            }
        }
    }

    func signalingServiceReceivedEndCall(_ service: CallSignalingService, fromPeer peerId: String) {
        NSLog("📞 [NativeSession] Received endCall from: \(peerId)")
        if !isCallEnded {
            DispatchQueue.main.async { [weak self] in
                self?.endCall()
            }
        }
    }

    func signalingService(_ service: CallSignalingService, remoteCameraStateChanged cameraOff: Bool, fromPeer peerId: String) {
        // No-op for voice calls
    }
}
#endif
