#if !targetEnvironment(simulator)
import Foundation
import WebRTC
import AVFoundation

// MARK: - Delegate Protocol
protocol NativeWebRTCManagerDelegate: AnyObject {
    func webRTCManager(_ manager: NativeWebRTCManager, didGenerateLocalSDP sdp: RTCSessionDescription, forPeer peerId: String)
    func webRTCManager(_ manager: NativeWebRTCManager, didGenerateICECandidate candidate: RTCIceCandidate, forPeer peerId: String)
    func webRTCManager(_ manager: NativeWebRTCManager, didConnectPeer peerId: String)
    func webRTCManager(_ manager: NativeWebRTCManager, didDisconnectPeer peerId: String)
    func webRTCManagerDidReceiveRemoteAudio(_ manager: NativeWebRTCManager)
    func webRTCManagerCallEnded(_ manager: NativeWebRTCManager)
    func webRTCManager(_ manager: NativeWebRTCManager, didReceiveRemoteVideoTrack track: RTCVideoTrack, forPeer peerId: String)
}

// Default empty implementation so audio-only callers don't need to implement video methods
extension NativeWebRTCManagerDelegate {
    func webRTCManager(_ manager: NativeWebRTCManager, didReceiveRemoteVideoTrack track: RTCVideoTrack, forPeer peerId: String) {}
}

// MARK: - NativeWebRTCManager
final class NativeWebRTCManager: NSObject {

    weak var delegate: NativeWebRTCManagerDelegate?

    // MARK: - Private State
    private let factory: RTCPeerConnectionFactory
    private var peerConnections: [String: RTCPeerConnection] = [:]
    private var delegateWrappers: [String: PeerConnectionDelegateWrapper] = [:]
    private var localAudioTrack: RTCAudioTrack?
    private(set) var localVideoTrack: RTCVideoTrack?
    private var videoSource: RTCVideoSource?
    private var cameraCapturer: RTCCameraVideoCapturer?
    private(set) var currentCameraPosition: AVCaptureDevice.Position = .front
    private var localStream: RTCMediaStream?
    private var isMuted: Bool = false
    private(set) var isVideoCall: Bool = false
    private let audioSession = AVAudioSession.sharedInstance()
    private var answerSetForPeer: Set<String> = []   // Guard: prevent duplicate answer processing

    // ICE servers come from TurnCredentialsProvider (call-server API, cached, with a
    // built-in fallback). STUN is used for direct P2P; TURN relay is fallback ONLY when
    // direct/STUN fails. WebRTC ICE priority: host > srflx (STUN) > relay (TURN).

    // MARK: - Init
    /// isVideo: set true for video calls (uses .videoChat mode + speaker default)
    init(isVideo: Bool = false) {
        self.isVideoCall = isVideo
        // Fetch TURN credentials while signaling runs, before any peer connection exists.
        TurnCredentialsProvider.prefetch()

        // Tell WebRTC to use manual audio — required for CallKit integration.
        let rtcAudioSession = RTCAudioSession.sharedInstance()
        rtcAudioSession.useManualAudio = true

        if !CallKitManager.shared.isAudioSessionReady {
            rtcAudioSession.isAudioEnabled = false
            NSLog("📞 [NativeWebRTC] Audio not yet active — isAudioEnabled=false (will activate on didActivate)")
        } else {
            NSLog("📞 [NativeWebRTC] CallKit audio ALREADY active — keeping isAudioEnabled=\(rtcAudioSession.isAudioEnabled)")
        }

        let config = RTCAudioSessionConfiguration.webRTC()
        config.category = AVAudioSession.Category.playAndRecord.rawValue
        if isVideo {
            config.categoryOptions = [.allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker]
            config.mode = AVAudioSession.Mode.videoChat.rawValue
        } else {
            config.categoryOptions = [.allowBluetooth, .allowBluetoothA2DP]
            config.mode = AVAudioSession.Mode.voiceChat.rawValue
        }
        RTCAudioSessionConfiguration.setWebRTC(config)
        NSLog("✅ [NativeWebRTC] RTCAudioSession: useManualAudio=true, mode=\(isVideo ? "videoChat" : "voiceChat")")

        RTCInitializeSSL()
        factory = RTCPeerConnectionFactory()
        super.init()
        NSLog("✅ [NativeWebRTC] RTCPeerConnectionFactory created (isVideo=\(isVideo))")
    }

    deinit {
        stopAll()
        RTCCleanupSSL()
    }

    // MARK: - Audio Setup

    /// Configure AVAudioSession for HD voice call (earpiece by default).
    /// Call this AFTER CallKit didActivate fires for incoming calls.
    func configureAudioSession(useEarpiece: Bool = true) {
        do {
            try audioSession.setCategory(.playAndRecord,
                                         mode: .voiceChat,
                                         options: [.allowBluetooth, .allowBluetoothA2DP])
            // HD audio: 48kHz sample rate for Opus wideband
            try audioSession.setPreferredSampleRate(48000)
            // Low-latency buffer for real-time voice
            try audioSession.setPreferredIOBufferDuration(0.005) // 5ms
            try audioSession.setActive(true, options: [.notifyOthersOnDeactivation])
            if useEarpiece {
                try audioSession.overrideOutputAudioPort(.none)
            } else {
                try audioSession.overrideOutputAudioPort(.speaker)
            }
            let route = audioSession.currentRoute
            NSLog("✅ [NativeWebRTC] HD audio configured. Rate: \(audioSession.sampleRate)Hz, Buffer: \(audioSession.ioBufferDuration)s, Output: \(route.outputs.map { $0.portType.rawValue })")
        } catch {
            NSLog("❌ [NativeWebRTC] Audio session config failed: \(error.localizedDescription)")
        }
    }

    func setAudioOutput(speaker: Bool) {
        do {
            try audioSession.overrideOutputAudioPort(speaker ? .speaker : .none)
            NSLog("🔊 [NativeWebRTC] Audio output → \(speaker ? "Speaker" : "Earpiece")")
        } catch {
            NSLog("❌ [NativeWebRTC] setAudioOutput failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Local Audio Track

    func createLocalAudioTrack() {
        guard localAudioTrack == nil else {
            NSLog("ℹ️ [NativeWebRTC] Local audio track already exists")
            return
        }
        let constraints = RTCMediaConstraints(
            mandatoryConstraints: nil,
            optionalConstraints: ["echoCancellation": "true",
                                  "noiseSuppression": "true",
                                  "autoGainControl": "true"]
        )
        let audioSource = factory.audioSource(with: constraints)
        let track = factory.audioTrack(with: audioSource, trackId: "audio0")
        track.isEnabled = true
        localAudioTrack = track
        let stream = factory.mediaStream(withStreamId: "localStream")
        stream.addAudioTrack(track)
        localStream = stream
        NSLog("✅ [NativeWebRTC] Local audio track + stream created")
    }

    // MARK: - Local Video Track (for video calls)

    func createLocalVideoTrack() {
        guard localVideoTrack == nil else { return }
        let source = factory.videoSource()
        videoSource = source
        let capturer = RTCCameraVideoCapturer(delegate: source)
        cameraCapturer = capturer
        let track = factory.videoTrack(with: source, trackId: "video0")
        track.isEnabled = true
        localVideoTrack = track

        // Add to existing stream or create one
        if let stream = localStream {
            stream.addVideoTrack(track)
        }

        startCapture(with: capturer)
        NSLog("✅ [NativeWebRTC] Local video track created + capturing")
    }

    private func startCapture(with capturer: RTCCameraVideoCapturer) {
        let devices = RTCCameraVideoCapturer.captureDevices()
        guard let device = devices.first(where: { $0.position == currentCameraPosition })
                ?? devices.first else {
            NSLog("❌ [NativeWebRTC] No camera device found")
            return
        }
        let formats = RTCCameraVideoCapturer.supportedFormats(for: device)
        let tw: Int32 = 640, th: Int32 = 480
        var best: AVCaptureDevice.Format?
        var bestDiff = Int32.max
        for f in formats {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            let diff = abs(d.width - tw) + abs(d.height - th)
            if diff < bestDiff { bestDiff = diff; best = f }
        }
        guard let format = best else { return }
        capturer.startCapture(with: device, format: format, fps: 30)
        let d = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        NSLog("📷 [NativeWebRTC] Capturing \(d.width)×\(d.height)@30fps (\(currentCameraPosition == .front ? "front" : "back"))")
    }

    func switchCamera() {
        guard let capturer = cameraCapturer else { return }
        currentCameraPosition = (currentCameraPosition == .front) ? .back : .front
        startCapture(with: capturer)
    }

    func setVideoEnabled(_ enabled: Bool) {
        localVideoTrack?.isEnabled = enabled
    }

    func stopVideoCapture() {
        cameraCapturer?.stopCapture()
        cameraCapturer = nil
    }

    // MARK: - Peer Connection

    func createPeerConnection(forPeer peerId: String) -> RTCPeerConnection? {
        if let existing = peerConnections[peerId] {
            NSLog("ℹ️ [NativeWebRTC] Peer connection already exists for: \(peerId)")
            return existing
        }

        let config = RTCConfiguration()
        config.iceServers = TurnCredentialsProvider.iceServers()
        // Note: GoogleWebRTC 1.0.136171 defaults to Plan B; Android M137 uses Unified Plan
        config.iceTransportPolicy = .all  // Use STUN/host first; TURN relay only as fallback
        config.continualGatheringPolicy = .gatherContinually
        // 0 (the WebRTC default) means candidates — including TURN allocations — are only
        // gathered when a call actually negotiates. A pool would open relay allocations
        // on our TURN server speculatively, before any call needs them.
        config.iceCandidatePoolSize = 0
        // Network resilience: allow ICE restart and use both IPv4/IPv6
        config.bundlePolicy = .maxBundle
        config.rtcpMuxPolicy = .require
        config.tcpCandidatePolicy = .enabled

        let constraints = RTCMediaConstraints(
            mandatoryConstraints: nil,
            optionalConstraints: ["DtlsSrtpKeyAgreement": "true"]
        )

        let wrapper = PeerConnectionDelegateWrapper(peerId: peerId, manager: self)
        delegateWrappers[peerId] = wrapper

        let pc = factory.peerConnection(with: config, constraints: constraints, delegate: wrapper)

        // Add local stream (addStream works as compatibility layer in Unified Plan)
        if let stream = localStream {
            pc.add(stream)
            NSLog("✅ [NativeWebRTC] Added local stream to peer: \(peerId)")
        }

        peerConnections[peerId] = pc
        NSLog("✅ [NativeWebRTC] RTCPeerConnection created for peer: \(peerId)")
        return pc
    }

    // MARK: - Offer / Answer

    /// Caller side: create offer and set local SDP
    func createOffer(forPeer peerId: String) {
        guard let pc = createPeerConnection(forPeer: peerId) else { return }

        var mandatory = ["OfferToReceiveAudio": "true"]
        if localVideoTrack != nil { mandatory["OfferToReceiveVideo"] = "true" }
        let constraints = RTCMediaConstraints(mandatoryConstraints: mandatory, optionalConstraints: nil)

        pc.offer(for: constraints) { [weak self] sdp, error in
            guard let self = self, let sdp = sdp else {
                NSLog("❌ [NativeWebRTC] createOffer failed for \(peerId): \(error?.localizedDescription ?? "nil")")
                return
            }
            pc.setLocalDescription(sdp) { error in
                if let error = error {
                    NSLog("❌ [NativeWebRTC] setLocalDescription (offer) failed: \(error.localizedDescription)")
                    return
                }
                NSLog("✅ [NativeWebRTC] Local SDP (offer) set for peer: \(peerId)")
                if self.delegate == nil {
                    NSLog("❌ [NativeWebRTC] DELEGATE IS NIL — offer will NOT be sent to Firebase!")
                } else {
                    NSLog("📤 [NativeWebRTC] Calling delegate.didGenerateLocalSDP for offer")
                }
                self.delegate?.webRTCManager(self, didGenerateLocalSDP: sdp, forPeer: peerId)
            }
        }
    }

    /// Sanitize SDP from newer WebRTC versions for compatibility with GoogleWebRTC 1.0
    private func sanitizeSDP(_ sdp: String) -> String {
        let lines = sdp.components(separatedBy: "\r\n")
        let filtered = lines.filter { line in
            // Remove attributes not supported by GoogleWebRTC 1.0.136171
            if line.hasPrefix("a=extmap-allow-mixed") { return false }
            return true
        }
        let result = filtered.joined(separator: "\r\n")
        NSLog("📝 [NativeWebRTC] SDP sanitized: \(sdp.count) → \(result.count) chars, removed \(lines.count - filtered.count) lines")
        return result
    }

    /// Receiver side: set remote offer SDP, create answer
    func handleRemoteOffer(_ sdpString: String, fromPeer peerId: String) {
        NSLog("📨 [NativeWebRTC] handleRemoteOffer from \(peerId), SDP length=\(sdpString.count)")
        // Log first 300 chars for debugging SDP format
        let preview = String(sdpString.prefix(300))
        NSLog("📝 [NativeWebRTC] SDP preview: \(preview)")
        let sanitized = sanitizeSDP(sdpString)
        let sdp = RTCSessionDescription(type: .offer, sdp: sanitized)
        guard let pc = createPeerConnection(forPeer: peerId) else { return }

        pc.setRemoteDescription(sdp) { [weak self] error in
            guard let self = self else { return }
            if let error = error {
                NSLog("❌ [NativeWebRTC] setRemoteDescription (offer) failed for \(peerId): \(error.localizedDescription)")
                return
            }
            NSLog("✅ [NativeWebRTC] Remote offer set for peer: \(peerId)")
            self.createAnswer(forPeer: peerId, pc: pc)
        }
    }

    private func createAnswer(forPeer peerId: String, pc: RTCPeerConnection) {
        var mandatory = ["OfferToReceiveAudio": "true"]
        if localVideoTrack != nil { mandatory["OfferToReceiveVideo"] = "true" }
        let constraints = RTCMediaConstraints(mandatoryConstraints: mandatory, optionalConstraints: nil)
        pc.answer(for: constraints) { [weak self] sdp, error in
            guard let self = self, let sdp = sdp else {
                NSLog("❌ [NativeWebRTC] createAnswer failed for \(peerId): \(error?.localizedDescription ?? "nil")")
                return
            }
            pc.setLocalDescription(sdp) { error in
                if let error = error {
                    NSLog("❌ [NativeWebRTC] setLocalDescription (answer) failed: \(error.localizedDescription)")
                    return
                }
                NSLog("✅ [NativeWebRTC] Local SDP (answer) set for peer: \(peerId)")
                self.delegate?.webRTCManager(self, didGenerateLocalSDP: sdp, forPeer: peerId)
            }
        }
    }

    /// Caller side: set remote answer SDP
    func handleRemoteAnswer(_ sdpString: String, fromPeer peerId: String) {
        guard let pc = peerConnections[peerId] else {
            NSLog("⚠️ [NativeWebRTC] No peer connection for answer from: \(peerId)")
            return
        }
        // An answer only fits while our offer is outstanding. This drops duplicates but still
        // accepts the answer to an ICE-restart offer (a per-peer "answered once" flag used to
        // throw those away, so a call could never recover after a network drop).
        guard pc.signalingState == .haveLocalOffer, !answerSetForPeer.contains(peerId) else {
            NSLog("⚠️ [NativeWebRTC] Ignoring answer from: \(peerId) (state \(pc.signalingState.rawValue))")
            return
        }
        answerSetForPeer.insert(peerId)
        let sanitized = sanitizeSDP(sdpString)
        let sdp = RTCSessionDescription(type: .answer, sdp: sanitized)
        pc.setRemoteDescription(sdp) { [weak self] error in
            if let error = error {
                self?.answerSetForPeer.remove(peerId)
                NSLog("❌ [NativeWebRTC] setRemoteDescription (answer) failed for \(peerId): \(error.localizedDescription)")
            } else {
                NSLog("✅ [NativeWebRTC] Remote answer set for peer: \(peerId)")
            }
        }
    }

    // MARK: - ICE Candidates

    func handleRemoteICECandidate(_ candidateDict: [String: Any], fromPeer peerId: String) {
        guard let sdpMid = candidateDict["sdpMid"] as? String,
              let sdpMLineIndex = candidateDict["sdpMLineIndex"] as? Int32,
              let sdp = candidateDict["candidate"] as? String else {
            NSLog("⚠️ [NativeWebRTC] Invalid ICE candidate dict from: \(peerId)")
            return
        }
        let candidate = RTCIceCandidate(sdp: sdp, sdpMLineIndex: sdpMLineIndex, sdpMid: sdpMid)
        guard let pc = peerConnections[peerId] else {
            NSLog("⚠️ [NativeWebRTC] No peer connection for ICE from: \(peerId)")
            return
        }
        pc.add(candidate)
    }

    // MARK: - Mute / Unmute

    func setMuted(_ muted: Bool) {
        isMuted = muted
        localAudioTrack?.isEnabled = !muted
        NSLog("🎤 [NativeWebRTC] Mic \(muted ? "MUTED" : "UNMUTED")")
    }

    // MARK: - RTCAudioSession (CallKit bridge)

    /// Call when CallKit audio session is active (didActivate or audio ready).
    /// This tells WebRTC's audio engine to start capturing mic audio.
    /// NOTE: didActivate now directly activates RTCAudioSession, so this may be a no-op.
    func activateAudioSession() {
        let rtcAudioSession = RTCAudioSession.sharedInstance()
        // ALWAYS call audioSessionDidActivate — even if isAudioEnabled is already true.
        // On lock screen + cold start, didActivate may have set isAudioEnabled=true before
        // the RTCPeerConnectionFactory and audio tracks existed. Re-calling ensures the
        // audio pipeline is properly connected to the now-existing tracks.
        let wasEnabled = rtcAudioSession.isAudioEnabled
        rtcAudioSession.audioSessionDidActivate(audioSession)
        rtcAudioSession.isAudioEnabled = true
        NSLog("✅ [NativeWebRTC] RTCAudioSession activated — mic capture enabled (wasEnabled=\(wasEnabled))")
    }

    /// Call on cleanup to release WebRTC audio.
    func deactivateAudioSession() {
        let rtcAudioSession = RTCAudioSession.sharedInstance()
        rtcAudioSession.audioSessionDidDeactivate(audioSession)
        rtcAudioSession.isAudioEnabled = false
        NSLog("🔴 [NativeWebRTC] RTCAudioSession deactivated")
    }

    // MARK: - ICE Restart (Network Resilience)

    /// Trigger ICE restart for a specific peer when connection drops.
    /// Creates a new offer with iceRestart=true to re-establish connectivity.
    func restartICE(forPeer peerId: String) {
        guard let pc = peerConnections[peerId] else {
            NSLog("⚠️ [NativeWebRTC] No peer connection for ICE restart: \(peerId)")
            return
        }

        NSLog("🔄 [NativeWebRTC] ICE restart for peer: \(peerId)")
        answerSetForPeer.remove(peerId)   // a new offer is outstanding; its answer must be applied
        var mandatory = ["IceRestart": "true", "OfferToReceiveAudio": "true"]
        if localVideoTrack != nil { mandatory["OfferToReceiveVideo"] = "true" }
        let constraints = RTCMediaConstraints(mandatoryConstraints: mandatory, optionalConstraints: nil)

        pc.offer(for: constraints) { [weak self] sdp, error in
            guard let self = self, let sdp = sdp else {
                NSLog("❌ [NativeWebRTC] ICE restart offer failed: \(error?.localizedDescription ?? "nil")")
                return
            }
            pc.setLocalDescription(sdp) { error in
                if let error = error {
                    NSLog("❌ [NativeWebRTC] ICE restart setLocal failed: \(error.localizedDescription)")
                    return
                }
                NSLog("✅ [NativeWebRTC] ICE restart offer set — sending to peer")
                self.delegate?.webRTCManager(self, didGenerateLocalSDP: sdp, forPeer: peerId)
            }
        }
    }

    func hasPeerConnection(forPeer peerId: String) -> Bool {
        return peerConnections[peerId] != nil
    }

    // MARK: - Relay video cap

    /// Outgoing video cap while media goes through our TURN relay. Direct (P2P/STUN) calls
    /// cost us nothing and stay uncapped. Capture is already 640x480, so relayed video is
    /// 480p at about 0.5 Mbps. Same as Android RelayVideoCap.
    static let relayMaxBitrateBps = 500_000
    private var relayTimers: [String: Timer] = [:]
    private var relayCapped: [String: Bool] = [:]

    /// Checks now and every 10 s (ICE can move between direct and relay mid-call). Main thread.
    func startRelayWatch(_ peerId: String) {
        guard relayTimers[peerId] == nil, peerConnections[peerId] != nil else { return }
        relayTimers[peerId] = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            self?.checkRelay(peerId)
        }
        checkRelay(peerId)
    }

    private func stopRelayWatch(_ peerId: String) {
        relayTimers.removeValue(forKey: peerId)?.invalidate()
        relayCapped.removeValue(forKey: peerId)
    }

    private func checkRelay(_ peerId: String) {
        guard let pc = peerConnections[peerId] else { return stopRelayWatch(peerId) }
        // GoogleWebRTC 1.0.136171 only has legacy stats.
        pc.stats(for: nil, statsOutputLevel: .standard) { [weak self] reports in
            let relay = NativeWebRTCManager.usesRelay(reports)
            DispatchQueue.main.async {
                guard let self = self, self.peerConnections[peerId] === pc,
                      self.relayCapped[peerId] != relay else { return }
                NativeWebRTCManager.applyVideoCap(pc, relay: relay)
                self.relayCapped[peerId] = relay
                NSLog(relay ? "🔗 [NativeWebRTC] Peer \(peerId) relayed via TURN: video capped at \(NativeWebRTCManager.relayMaxBitrateBps / 1000) kbps"
                            : "🔗 [NativeWebRTC] Peer \(peerId) direct: video cap removed")
            }
        }
    }

    /// True when the active ICE candidate pair has a relay candidate on either side
    /// (legacy stats: googCandidatePair with googActiveConnection == "true").
    static func usesRelay(_ reports: [RTCLegacyStatsReport]) -> Bool {
        for r in reports where r.type == "googCandidatePair" && r.values["googActiveConnection"] == "true" {
            return r.values["googLocalCandidateType"] == "relay" || r.values["googRemoteCandidateType"] == "relay"
        }
        return false
    }

    /// Sets (relay) or clears (direct) the bitrate cap on every outgoing video encoding.
    static func applyVideoCap(_ pc: RTCPeerConnection, relay: Bool) {
        for sender in pc.senders where sender.track?.kind == kRTCMediaStreamTrackKindVideo {
            let params = sender.parameters
            guard !params.encodings.isEmpty else { continue }
            for encoding in params.encodings {
                encoding.maxBitrateBps = relay ? NSNumber(value: relayMaxBitrateBps) : nil
            }
            sender.parameters = params
        }
    }

    // MARK: - Cleanup

    func removePeer(_ peerId: String) {
        guard let pc = peerConnections[peerId] else { return }
        stopRelayWatch(peerId)
        pc.close()
        peerConnections.removeValue(forKey: peerId)
        answerSetForPeer.remove(peerId)
        NSLog("🔴 [NativeWebRTC] Peer connection closed for: \(peerId)")
    }

    func stopAll() {
        stopVideoCapture()
        Array(relayTimers.keys).forEach { stopRelayWatch($0) }
        peerConnections.values.forEach { $0.close() }
        peerConnections.removeAll()
        delegateWrappers.removeAll()
        answerSetForPeer.removeAll()
        localAudioTrack = nil
        localVideoTrack = nil
        videoSource = nil
        localStream = nil
        NSLog("🔴 [NativeWebRTC] All peer connections closed")
    }

    // MARK: - Internal Callbacks (called by PeerConnectionDelegateWrapper)

    fileprivate func onICECandidate(_ candidate: RTCIceCandidate, peerId: String) {
        NSLog("🧊 [NativeWebRTC] ICE candidate for \(peerId): \(candidate.sdpMid ?? "nil")")
        delegate?.webRTCManager(self, didGenerateICECandidate: candidate, forPeer: peerId)
    }

    fileprivate func onRemoteStreamAdded(_ stream: RTCMediaStream, peerId: String) {
        NSLog("🔊 [NativeWebRTC] Remote stream from peer: \(peerId), audio=\(stream.audioTracks.count), video=\(stream.videoTracks.count)")
        if !stream.audioTracks.isEmpty {
            delegate?.webRTCManagerDidReceiveRemoteAudio(self)
        }
        if let videoTrack = stream.videoTracks.first {
            NSLog("📹 [NativeWebRTC] Remote video track received from: \(peerId)")
            delegate?.webRTCManager(self, didReceiveRemoteVideoTrack: videoTrack, forPeer: peerId)
        }
    }
}

// MARK: - PeerConnectionDelegateWrapper
private final class PeerConnectionDelegateWrapper: NSObject, RTCPeerConnectionDelegate {
    let peerId: String
    weak var manager: NativeWebRTCManager?
    private var connectedReported = false

    init(peerId: String, manager: NativeWebRTCManager) {
        self.peerId = peerId
        self.manager = manager
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {
        NSLog("🔗 [NativeWebRTC] Peer \(peerId) signaling: \(stateChanged.rawValue)")
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {
        manager?.onRemoteStreamAdded(stream, peerId: peerId)
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {
        NSLog("🔴 [NativeWebRTC] Peer \(peerId) removed stream")
    }

    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        NSLog("🔗 [NativeWebRTC] Peer \(peerId) ICE: \(newState.rawValue)")
        switch newState {
        case .connected, .completed:
            if !connectedReported {
                connectedReported = true
            }
            // Always report connect — needed for ICE restart reconnection
            manager?.delegate?.webRTCManager(manager!, didConnectPeer: peerId)
            let id = peerId
            DispatchQueue.main.async { [weak manager] in manager?.startRelayWatch(id) }
        case .disconnected:
            // Temporary disconnect — ICE restart may recover this
            // Reset connectedReported so reconnection can be reported
            connectedReported = false
            manager?.delegate?.webRTCManager(manager!, didDisconnectPeer: peerId)
        case .failed, .closed:
            // Permanent failure — report disconnect
            connectedReported = false
            manager?.delegate?.webRTCManager(manager!, didDisconnectPeer: peerId)
        default: break
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {
        NSLog("🔗 [NativeWebRTC] Peer \(peerId) ICE gathering: \(newState.rawValue)")
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        manager?.onICECandidate(candidate, peerId: peerId)
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}

    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
}
#endif
