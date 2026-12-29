//
//  NativeVideoCallSession.swift
//  Enclosure
//
//  Fully native WebRTC video call session.
//  Uses NativeWebRTCManager + CallSignalingService — same pattern as NativeVoiceCallSession.
//  No PeerJS, no WebView.
//

#if !targetEnvironment(simulator)
import Foundation
import WebRTC
import AVFoundation
import AVKit
import UIKit

final class NativeVideoCallSession: ObservableObject {

    // MARK: - Published State (drives UI)

    @Published var shouldDismiss = false
    @Published var isCallConnected = false
    @Published var isMicrophoneMuted = false
    @Published var isCameraOff = false
    @Published var isRemoteCameraOff = false
    @Published var callerName = "Unknown"
    @Published var callDuration: TimeInterval = 0

    // Video renderers — set by NativeVideoCallScreen before start()
    var localRenderer: RTCEAGLVideoView?
    var remoteRenderer: RTCEAGLVideoView?

    let payload: VideoCallPayload

    // MARK: - Private

    private let roomId: String
    private let myUid: String
    private let myName: String
    private let myPhoto: String
    private let myPeerId: String

    private(set) var webRTCManager: NativeWebRTCManager?
    private var signalingService: CallSignalingService?

    private(set) var remoteVideoTrack: RTCVideoTrack?
    private var callTimer: Timer?
    private var callKitAudioReadyObserver: NSObjectProtocol?

    private var hasStarted = false
    private var isCallEnded = false
    private var peerSeen = false   // someone else has been in the room
    fileprivate var movedToGroup = false   // #19
    private var removeCallNotificationSent = false
    private var disconnectWorkItem: DispatchWorkItem?
    private var ringtonePlayer: AVAudioPlayer?
    private let audioSession = AVAudioSession.sharedInstance()

    // System PiP (background PiP)
    private(set) var systemPiPController: VideoCallPiPController?
    private var appBackgroundObserver: NSObjectProtocol?
    private var appForegroundObserver: NSObjectProtocol?

    // MARK: - Init

    init(payload: VideoCallPayload) {
        self.payload = payload
        self.roomId = payload.roomId ?? Self.generateRoomId()
        self.myUid = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        self.myName = UserDefaults.standard.string(forKey: Constant.full_name) ?? "Name"
        self.myPhoto = UserDefaults.standard.string(forKey: Constant.profilePic) ?? ""
        self.myPeerId = UUID().uuidString
        self.callerName = payload.receiverName.isEmpty ? "Unknown" : payload.receiverName

        NSLog("📹 [VideoSession] init roomId=\(roomId) isSender=\(payload.isSender) myPeerId=\(myPeerId)")
    }

    // MARK: - Start

    private var declineToken: NSObjectProtocol?   // #16h-2: callee's decline through the realtime inbox

    private func listenForDecline() {
        guard payload.isSender else { return }
        // Enclosure Web: the callee's linked browsers ring too (the server gives "ring" only to them)
        CallSignals.send(to: payload.receiverId, type: CallSignals.ring, video: true, roomId: roomId)
        CallSignals.stop(declineToken)
        declineToken = CallSignals.once(type: CallSignals.decline, video: true,
                                        from: payload.receiverId, roomId: roomId) { [weak self] in
            guard let self = self, !self.isCallConnected, !self.isCallEnded else { return }
            // Taken on another of their devices (e.g. Enclosure Web answered while their phone was
            // declined): they are in the room, so this decline does not end the call.
            if self.peerSeen { NSLog("📞 [VideoSession] Decline ignored: the callee is already in the call"); return }
            NSLog("📞 [VideoSession] Callee declined")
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
        guard !hasStarted else { return }
        hasStarted = true
        // server call log, as Android's call screen does when it opens: 0 = I call, 1 = I answered
        CallEvents.logToServer(otherUid: payload.receiverId, video: true, flag: payload.isSender ? "0" : "1")

        setupWebRTC()
        setupSignaling()

        // Handle audio: for incoming calls, CallKit owns audio session.
        if payload.isSender {
            webRTCManager?.configureAudioSession(useEarpiece: false) // speaker for video
            webRTCManager?.activateAudioSession()
            startRingtone()
        } else {
            if CallKitManager.shared.isAudioSessionReady {
                NSLog("✅ [VideoSession] CallKit audio already active")
                webRTCManager?.activateAudioSession()
            } else {
                NSLog("📞 [VideoSession] Deferring audio until CallKit didActivate")
                callKitAudioReadyObserver = NotificationCenter.default.addObserver(
                    forName: NSNotification.Name("CallKitAudioSessionReady"),
                    object: nil, queue: .main
                ) { [weak self] _ in
                    guard let self = self else { return }
                    NSLog("✅ [VideoSession] CallKit didActivate → activating WebRTC audio")
                    self.webRTCManager?.activateAudioSession()
                    if let obs = self.callKitAudioReadyObserver {
                        NotificationCenter.default.removeObserver(obs)
                        self.callKitAudioReadyObserver = nil
                    }
                }
                // Fallback
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                    guard let self = self, !self.isCallEnded, self.callKitAudioReadyObserver != nil else { return }
                    NSLog("⚠️ [VideoSession] Audio fallback timer — force-activating")
                    self.webRTCManager?.activateAudioSession()
                    if let obs = self.callKitAudioReadyObserver {
                        NotificationCenter.default.removeObserver(obs)
                        self.callKitAudioReadyObserver = nil
                    }
                }
            }
        }
        // Observe app lifecycle for system PiP
        appBackgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.systemPiPController?.startPiP()
        }
        appForegroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.systemPiPController?.stopPiP()
        }

        NSLog("📹 [VideoSession] start() complete")
    }

    /// Set up system PiP — call from MainActivityOld (persistent view hierarchy)
    func setupSystemPiP(sourceView: UIView) {
        guard systemPiPController == nil else { return }
        let controller = VideoCallPiPController()
        controller.setup(sourceView: sourceView)
        controller.onRestoreFromPiP = { [weak self] in
            guard self != nil else { return }
            DispatchQueue.main.async {
                ActiveCallManager.shared.isInPiPMode = false
            }
        }
        self.systemPiPController = controller
        // Attach tracks that are already available
        if let track = remoteVideoTrack {
            controller.attachRemoteTrack(track)
        }
        if let localTrack = webRTCManager?.localVideoTrack {
            controller.attachLocalTrack(localTrack)
        }
        NSLog("✅ [VideoSession] System PiP controller set up (local + remote)")
    }

    // MARK: - WebRTC Setup

    private func setupWebRTC() {
        let manager = NativeWebRTCManager(isVideo: true)
        manager.delegate = self
        manager.createLocalAudioTrack()
        manager.createLocalVideoTrack()
        self.webRTCManager = manager

        // Attach local renderer to local video track
        if let lr = localRenderer, let vt = manager.localVideoTrack {
            vt.add(lr)
            NSLog("📹 [VideoSession] local renderer attached")
        }
        // Attach local track to system PiP if already set up
        if let vt = manager.localVideoTrack {
            systemPiPController?.attachLocalTrack(vt)
        }
        NSLog("✅ [VideoSession] WebRTC manager ready (audio + video)")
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
        NSLog("✅ [VideoSession] Signaling service started")
    }

    // MARK: - Public API

    func stop() {
        // Only send removeVideoCallNotification if call was NOT connected (missed call).
        // Sending after a connected call leaves stale entries in Firebase.
        if isCallEnded && payload.isSender && !isCallConnected {
            sendRemoveCallNotificationIfNeeded()
        }
        performCleanup(removeRoom: isCallEnded)
    }

    /// Called by ActiveCallManager when CallKit didActivate fires
    func activateWebRTCAudio() {
        webRTCManager?.activateAudioSession()
        NSLog("✅ [VideoSession] WebRTC audio activated via ActiveCallManager")
        // Start ringtone for outgoing calls after audio activation (incoming path)
        if payload.isSender && !isCallConnected && !(ringtonePlayer?.isPlaying ?? false) {
            startRingtone()
        }
    }

    func toggleMicrophone() {
        isMicrophoneMuted.toggle()
        webRTCManager?.setMuted(isMicrophoneMuted)
        NSLog("🎤 [VideoSession] mic \(isMicrophoneMuted ? "MUTED" : "UNMUTED")")
    }

    func toggleCamera() {
        isCameraOff.toggle()
        webRTCManager?.setVideoEnabled(!isCameraOff)
        signalingService?.sendCameraState(cameraOff: isCameraOff)
        NSLog("📷 [VideoSession] camera \(isCameraOff ? "OFF" : "ON")")
    }

    func switchCamera() {
        guard !isCameraOff else { return }
        webRTCManager?.switchCamera()
        NSLog("🔄 [VideoSession] camera switched")
    }

    func endCall() {
        guard !isCallEnded else { return }
        isCallEnded = true
        CallSignals.stop(declineToken)
        NSLog("📹 [VideoSession] ending call")

        // Dismiss UI immediately
        DispatchQueue.main.async { self.shouldDismiss = true }

        // Send end signal
        signalingService?.sendEndCall()

        // End CallKit
        if let uuid = CallKitManager.shared.getCallUUID(for: roomId) {
            CallKitManager.shared.endCall(uuid: uuid, reason: .remoteEnded)
        }

        cleanupRemoveCallNotificationForSelf()

        // Cleanup
        DispatchQueue.main.async { [weak self] in
            self?.performCleanup(removeRoom: true)
        }
    }

    // MARK: - Cleanup

    private var callRecorded = false

    /// The call in the chat with this person (CallEvents): its length or "No answer".
    fileprivate func recordCallInChat() {
        guard !callRecorded else { return }
        callRecorded = true
        let state: CallEvents.State = isCallConnected ? .answered : (payload.isSender ? .noAnswer : .answered)
        CallEvents.record(otherUid: payload.receiverId, roomId: roomId, video: true,
                          outgoing: payload.isSender, state: state, seconds: Int(callDuration))
    }

    fileprivate func performCleanup(removeRoom: Bool) {
        recordCallInChat()
        // Send removeVideoCallNotification for missed calls (sender, not connected).
        // Same pattern as voice calls — only when call ended without connecting.
        if isCallEnded && payload.isSender && !isCallConnected {
            sendRemoveCallNotificationIfNeeded()
        }
        stopRingtone()
        disconnectWorkItem?.cancel()
        disconnectWorkItem = nil
        callTimer?.invalidate()
        callTimer = nil

        if let obs = callKitAudioReadyObserver {
            NotificationCenter.default.removeObserver(obs)
            callKitAudioReadyObserver = nil
        }

        // Remove renderers
        if let lr = localRenderer { webRTCManager?.localVideoTrack?.remove(lr) }
        if let rr = remoteRenderer { remoteVideoTrack?.remove(rr) }
        if let track = remoteVideoTrack { systemPiPController?.detachRemoteTrack(track) }
        if let localTrack = webRTCManager?.localVideoTrack { systemPiPController?.detachLocalTrack(localTrack) }
        remoteVideoTrack = nil

        // Tear down system PiP
        systemPiPController?.tearDown()
        systemPiPController = nil
        if let obs = appBackgroundObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = appForegroundObserver { NotificationCenter.default.removeObserver(obs) }
        appBackgroundObserver = nil
        appForegroundObserver = nil

        webRTCManager?.deactivateAudioSession()
        webRTCManager?.stopAll()
        webRTCManager = nil

        signalingService?.stop(removeRoom: removeRoom)
        signalingService = nil

        // Clear from ActiveCallManager (dismisses in-app PiP overlay)
        ActiveCallManager.shared.clearVideoSession()

        NSLog("🔴 [VideoSession] cleanup complete")
    }

    // MARK: - Call Connected

    private func onCallConnected() {
        guard !isCallConnected else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.isCallConnected = true
            CallEvents.record(otherUid: self.payload.receiverId, roomId: self.roomId, video: true,
                              outgoing: self.payload.isSender, state: .ongoing, seconds: 0)
            self.stopRingtone()
            self.startCallTimer()
            NSLog("✅✅✅ [VideoSession] CALL CONNECTED!")
        }
    }

    // MARK: - Timer

    private func startCallTimer() {
        callTimer?.invalidate()
        callDuration = 0
        callTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            DispatchQueue.main.async { self?.callDuration += 1 }
        }
    }

    // MARK: - Ringtone

    private func startRingtone() {
        guard payload.isSender else { return }
        ringtonePlayer?.stop()
        ringtonePlayer = nil
        if let url = Bundle.main.url(forResource: "ringtone", withExtension: "mp3") {
            do {
                ringtonePlayer = try AVAudioPlayer(contentsOf: url)
                ringtonePlayer?.numberOfLoops = -1
                ringtonePlayer?.volume = 1.0
                ringtonePlayer?.prepareToPlay()
                // Video calls default to speaker
                try audioSession.overrideOutputAudioPort(.speaker)
                ringtonePlayer?.play()
                NSLog("🔔 [VideoSession] Ringtone started (speaker)")
            } catch {
                NSLog("❌ [VideoSession] Failed to start ringtone: \(error.localizedDescription)")
            }
        } else {
            NSLog("❌ [VideoSession] ringtone.mp3 not found in bundle")
        }
    }

    private func stopRingtone() {
        ringtonePlayer?.stop()
        ringtonePlayer = nil
    }

    // MARK: - Notifications

    private func sendRemoveCallNotificationIfNeeded() {
        guard !removeCallNotificationSent else { return }
        let receiverId = payload.receiverId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !receiverId.isEmpty else { return }
        removeCallNotificationSent = true
        CallSignals.send(to: receiverId, type: CallSignals.cancel, video: true, roomId: roomId)   // #16h-2: through the realtime inbox
        NSLog("📤 [VideoSession] removeVideoCallNotification sent to \(receiverId)")
    }

    private func cleanupRemoveCallNotificationForSelf() {
        // #16h-2: nothing to clean up (cancel signals go through the realtime inbox)
    }

    private static func generateRoomId() -> String {
        "room_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
    }
}

// MARK: - NativeWebRTCManagerDelegate

extension NativeVideoCallSession: NativeWebRTCManagerDelegate {

    func webRTCManager(_ manager: NativeWebRTCManager, didGenerateLocalSDP sdp: RTCSessionDescription, forPeer peerId: String) {
        NSLog("📤 [VideoSession] SDP (\(sdp.type.rawValue)) for peer: \(peerId)")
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
        NSLog("✅ [VideoSession] Peer connected: \(peerId)")
        // Cancel any pending disconnect timer — ICE recovered
        disconnectWorkItem?.cancel()
        disconnectWorkItem = nil
        onCallConnected()
    }

    func webRTCManager(_ manager: NativeWebRTCManager, didDisconnectPeer peerId: String) {
        NSLog("🔴 [VideoSession] Peer disconnected: \(peerId)")
        guard !isCallEnded else { return }
        // ICE 'closed' fires during cleanup — ignore if webRTCManager already nil
        guard webRTCManager != nil else { return }
        // Cancel any existing timer before starting a new one
        disconnectWorkItem?.cancel()
        // Allow brief recovery window before ending (ICE disconnects can be transient)
        let workItem = DispatchWorkItem { [weak self] in
            guard let self = self, !self.isCallEnded else { return }
            NSLog("🔴 [VideoSession] Peer still disconnected after 3s — ending call")
            self.endCall()
        }
        disconnectWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: workItem)
    }

    func webRTCManagerDidReceiveRemoteAudio(_ manager: NativeWebRTCManager) {
        NSLog("🔊 [VideoSession] Remote audio received")
    }

    func webRTCManagerCallEnded(_ manager: NativeWebRTCManager) {
        DispatchQueue.main.async { [weak self] in self?.endCall() }
    }

    func webRTCManager(_ manager: NativeWebRTCManager, didReceiveRemoteVideoTrack track: RTCVideoTrack, forPeer peerId: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.remoteVideoTrack = track
            if let rr = self.remoteRenderer {
                track.add(rr)
                NSLog("📹 [VideoSession] Remote video attached to renderer")
            }
            // Also attach system PiP remote renderer
            self.systemPiPController?.attachRemoteTrack(track)
        }
    }
}

// MARK: - CallSignalingDelegate

// MARK: - #19 Group call: a third person in the room moves everyone to the SFU (WhatsApp style)

extension NativeVideoCallSession {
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
        NSLog("👥 [NativeVideoCallSession] \(others.count + 1) people in room: moving to the group call")
        CallSignals.stop(declineToken)
        signalingService?.detach()    // keep our place in the room; the group screen takes it over
        signalingService = nil
        if let uuid = CallKitManager.shared.getCallUUID(for: roomId) {
            CallKitManager.shared.endCall(uuid: uuid, reason: .remoteEnded)
        }
        performCleanup(removeRoom: false)
        shouldDismiss = true
        GroupCallPresenter.start(callRoomId: roomId, myPeerId: myPeerId, video: true, others: others)
    }
}

extension NativeVideoCallSession: CallSignalingDelegate {

    func signalingService(_ service: CallSignalingService, peerJoined peerId: String, name: String, photo: String) {
        NSLog("👤 [VideoSession] Peer joined: \(peerId) (\(name))")
        DispatchQueue.main.async { [weak self] in self?.peerSeen = true }
        DispatchQueue.main.async { [weak self] in
            // The name I saved for them (shown when the call started) wins over the name they set
            // themselves; theirs only fills in when we had none.
            if let self = self, !name.isEmpty, self.callerName.isEmpty || self.callerName == "Unknown" {
                self.callerName = name
            }
        }
        // Sender creates the offer immediately; receiver waits for it via didReceiveOffer.
        if payload.isSender {
            NSLog("📹 [VideoSession] Sender — creating offer for peer: \(peerId)")
            webRTCManager?.createOffer(forPeer: peerId)
        } else {
            NSLog("📹 [VideoSession] Receiver — waiting for offer from: \(peerId)")
            // No fallback offer: the signaling server holds the caller's offer until we get it,
            // and a second offer from our side collided with it (glare; old WebRTC can't roll back).
        }
    }

    func signalingService(_ service: CallSignalingService, didReceiveOffer sdp: String, fromPeer peerId: String) {
        NSLog("📨 [VideoSession] Received offer from: \(peerId)")
        webRTCManager?.handleRemoteOffer(sdp, fromPeer: peerId)
    }

    func signalingService(_ service: CallSignalingService, didReceiveAnswer sdp: String, fromPeer peerId: String) {
        NSLog("📨 [VideoSession] Received answer from: \(peerId)")
        webRTCManager?.handleRemoteAnswer(sdp, fromPeer: peerId)
    }

    func signalingService(_ service: CallSignalingService, didReceiveICECandidate candidate: [String: Any], fromPeer peerId: String) {
        webRTCManager?.handleRemoteICECandidate(candidate, fromPeer: peerId)
    }

    func signalingServicePeerCountDroppedToZero(_ service: CallSignalingService) {
        // If call was already connected via WebRTC, ignore Firebase peer count
        // (WebRTC connection is independent of Firebase peer entries)
        if isCallConnected {
            NSLog("📹 [VideoSession] Peer count 0 but call already connected — ignoring")
            return
        }
        NSLog("📹 [VideoSession] Peer count 0 — ending call")
        if !isCallEnded {
            DispatchQueue.main.async { [weak self] in self?.endCall() }
        }
    }

    func signalingServiceReceivedEndCall(_ service: CallSignalingService, fromPeer peerId: String) {
        NSLog("📹 [VideoSession] Received endCall from: \(peerId)")
        if !isCallEnded {
            DispatchQueue.main.async { [weak self] in self?.endCall() }
        }
    }

    func signalingService(_ service: CallSignalingService, remoteCameraStateChanged cameraOff: Bool, fromPeer peerId: String) {
        NSLog("📹 [VideoSession] Remote camera state changed: \(cameraOff ? "OFF" : "ON") from \(peerId)")
        DispatchQueue.main.async { [weak self] in
            self?.isRemoteCameraOff = cameraOff
        }
    }
}
#endif
