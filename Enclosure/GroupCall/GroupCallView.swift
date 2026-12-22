import SwiftUI
import UIKit
import LiveKit

/// #19 group call (3+ people), same behaviour as Android GroupCallActivity: a 1:1 call screen
/// hands over to this one when a third person joins (WhatsApp style); people invited later come
/// straight here. Leaving never ends the call for the others; alone for 20 s -> leave.
final class GroupCallController: ObservableObject {
    struct Member: Identifiable {
        let id: String            // app uid ("" = us)
        var name: String
        var photo: String
        var video: VideoTrack?
        var videoMuted = false
    }

    @Published var members: [Member] = []
    @Published var status = "Connecting..."
    @Published var micOn = true
    @Published var cameraOn: Bool
    @Published var speakerOn: Bool
    @Published var showAddMember = false

    let callRoomId: String
    let video: Bool
    private let presence: GroupCallPresence
    private let room = GroupCallRoom()
    private var people: [String: (name: String, photo: String)] = [:]
    /// The names I saved (my chat list), as on the 1:1 call screens; they win over people's own names.
    private var saved: [String: String] = [:]
    private var ended = false
    private var sawSomeone = false
    private var aloneWork: DispatchWorkItem?
    var onEnd: (() -> Void)?

    init(callRoomId: String, myPeerId: String, video: Bool, others: [GroupCallPresence.Peer]) {
        self.callRoomId = callRoomId
        self.video = video
        cameraOn = video
        speakerOn = video
        let myName = UserDefaults.standard.string(forKey: Constant.full_name) ?? "Me"
        let myPhoto = UserDefaults.standard.string(forKey: Constant.profilePic) ?? ""
        presence = GroupCallPresence(roomId: callRoomId, myPeerId: myPeerId, myName: myName, myPhoto: myPhoto)
        members = [Member(id: "", name: "You", photo: myPhoto)]
        for p in others where !p.uid.isEmpty { people[p.uid] = (p.name, p.photo) }
        wire()
        ChatCacheManager.shared.fetchChats { [weak self] chats in
            guard let self = self else { return }
            for c in chats where !c.uid.isEmpty && !c.fullName.trimmingCharacters(in: .whitespaces).isEmpty {
                self.saved[c.uid] = c.fullName
            }
            for (uid, p) in self.people { self.people[uid] = (self.saved[uid] ?? p.name, p.photo) }
            for i in self.members.indices where !self.members[i].id.isEmpty {
                if let n = self.saved[self.members[i].id] { self.members[i].name = n }
            }
        }
    }

    func start() {
        presence.onPeers = { [weak self] peers in
            guard let self = self else { return }
            for p in peers where !p.uid.isEmpty && (self.people[p.uid]?.name ?? "").isEmpty {
                let name = self.saved[p.uid] ?? p.name
                self.people[p.uid] = (name, p.photo)
                if let i = self.members.firstIndex(where: { $0.id == p.uid }) {
                    self.members[i].name = name
                    self.members[i].photo = p.photo
                }
            }
        }
        presence.start()
        join(attempt: 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
            if let self = self, !self.ended, !self.sawSomeone { self.leave() }
        }
    }

    private func join(attempt: Int) {
        let call = callRoomId
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let j = try GroupCallRoom.fetchJoin(callRoomId: call)
                DispatchQueue.main.async {
                    guard let self = self, !self.ended else { return }
                    NSLog("📞 [GroupCall] joining SFU room \(j.room) as \(j.identity)")
                    self.room.connect(j, camera: self.video)
                }
            } catch {
                NSLog("⚠️ [GroupCall] token failed (attempt \(attempt)): \(error)")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5 * Double(attempt + 1)) {
                    guard let self = self, !self.ended else { return }
                    if attempt < 6 { self.join(attempt: attempt + 1) }
                    else { self.status = "Could not connect"; self.leave(after: 2.5) }
                }
            }
        }
    }

    private func wire() {
        room.onConnected = { [weak self] in self?.updateStatus() }
        room.onJoined = { [weak self] id in
            guard let self = self else { return }
            self.sawSomeone = true
            self.aloneWork?.cancel()
            if !self.members.contains(where: { $0.id == id }) {
                let p = self.people[id]
                self.members.append(Member(id: id, name: p?.name ?? "", photo: p?.photo ?? ""))
            }
            self.updateStatus()
        }
        room.onLeft = { [weak self] id in
            guard let self = self else { return }
            self.members.removeAll { $0.id == id }
            self.updateStatus()
            if self.room.remoteCount == 0 {
                let w = DispatchWorkItem { [weak self] in
                    if let self = self, self.room.remoteCount == 0 { self.leave() }
                }
                self.aloneWork?.cancel()
                self.aloneWork = w
                DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: w)
            }
        }
        room.onVideo = { [weak self] id, track in
            guard let self = self else { return }
            let key = id == (UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? "") ? "" : id   // our tile is ""
            if let i = self.members.firstIndex(where: { $0.id == key }) { self.members[i].video = track }
        }
        room.onVideoMuted = { [weak self] id, muted in
            guard let self = self, let i = self.members.firstIndex(where: { $0.id == id }) else { return }
            self.members[i].videoMuted = muted
        }
        room.onDisconnected = { [weak self] in self?.leave() }
    }

    private func updateStatus() {
        status = (video ? "Group video call" : "Group voice call") + " · \(room.remoteCount + 1) people"
    }

    func toggleMic() { micOn.toggle(); room.setMicrophone(micOn) }
    func toggleCamera() {
        cameraOn.toggle()
        room.setCamera(cameraOn)
        if let i = members.firstIndex(where: { $0.id == "" }) { members[i].videoMuted = !cameraOn }
    }
    func flipCamera() { room.switchCamera() }
    func toggleSpeaker() { speakerOn.toggle(); room.setSpeaker(speakerOn) }

    func leave(after delay: Double = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self, !self.ended else { return }
            self.ended = true
            self.aloneWork?.cancel()
            self.room.leave()
            self.presence.stop()
            self.onEnd?()
        }
    }
}

struct GroupCallView: View {
    @ObservedObject var model: GroupCallController
    @State private var connectedAt: Date?

    var body: some View {
        if model.video { videoBody } else { voiceBody }
    }

    // MARK: - Voice: the 1:1 voice call screen's look (NativeVoiceCallScreen), Android same
    private var others: [GroupCallController.Member] { model.members.filter { !$0.id.isEmpty } }

    private var voiceBody: some View {
        let top = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first?.windows.first?.safeAreaInsets.top ?? 47
        return ZStack {
            Color.black.ignoresSafeArea()
            if let bg = UIImage(named: "callnewmodernbg") {
                Image(uiImage: bg).resizable().scaledToFill().ignoresSafeArea()
            }
            VStack(spacing: 0) {
                Spacer().frame(height: 180)
                HStack(spacing: -22) {
                    ForEach(Array(others.prefix(4))) { m in
                        avatar(m).frame(width: others.count <= 1 ? 120 : 96, height: others.count <= 1 ? 120 : 96)
                            .clipShape(Circle())
                            .overlay(Circle().stroke(Color(red: 1/255, green: 18/255, blue: 36/255), lineWidth: 3))
                    }
                }
                Text(others.isEmpty ? "Group call" : others.map { $0.name.isEmpty ? "Member" : $0.name }.joined(separator: ", "))
                    .font(.system(size: others.count > 1 ? 22 : 28, weight: .bold)).foregroundColor(.white)
                    .lineLimit(2).minimumScaleFactor(0.8).multilineTextAlignment(.center).padding(.horizontal, 24)
                    .padding(.top, 24)
                if let at = connectedAt {
                    TimelineView(.periodic(from: at, by: 1)) { ctx in
                        let sec = Int(ctx.date.timeIntervalSince(at))
                        Text(String(format: "%02d:%02d", sec / 60, sec % 60))
                            .font(.system(size: 16)).foregroundColor(.white.opacity(0.5)).monospacedDigit()
                    }
                    .padding(.top, 8)
                }
                Text(others.isEmpty ? "Connecting..." : "\(others.count + 1) people · 🔒 End-to-end encrypted")
                    .font(.system(size: 16)).foregroundColor(.white.opacity(0.5)).padding(.top, 8)
                Spacer()
            }
            VStack {
                HStack {
                    topButton(asset: "back_arrow", fallback: "chevron.left") { GroupCallPresenter.minimise() }
                        .accessibilityLabel("Back to chats")
                    Spacer()
                    topButton(asset: "add_member", fallback: "person.badge.plus") { model.showAddMember = true }
                }
                .padding(.horizontal, 22).padding(.top, 20 + top)
                Spacer()
            }
            VStack {
                Spacer()
                HStack(spacing: 0) {
                    labelled("Mute") {
                        voiceButton(asset: model.micOn ? "mic" : "mic_muted",
                                    fallback: model.micOn ? "mic.fill" : "mic.slash.fill", on: !model.micOn) { model.toggleMic() }
                    }
                    labelled("End Call") {
                        Button { model.leave() } label: {
                            ZStack {
                                Circle().fill(Color(red: 244/255, green: 67/255, blue: 54/255)).frame(width: 65, height: 65)
                                    .shadow(color: .black.opacity(0.3), radius: 6, y: 3)
                                icon("end_call", "phone.down.fill")
                            }
                        }
                    }
                    labelled("Speaker") {
                        voiceButton(asset: "speaker", fallback: "speaker.wave.3.fill", on: model.speakerOn) { model.toggleSpeaker() }
                    }
                }
                .padding(.horizontal, 24).padding(.bottom, 80)
            }
        }
        .ignoresSafeArea()
        .onChange(of: others.count) { n in
            if n > 0 && connectedAt == nil { connectedAt = Date() }
        }
        .onAppear { if !others.isEmpty && connectedAt == nil { connectedAt = Date() } }
        .sheet(isPresented: $model.showAddMember) {
            AddMemberSheet(roomId: model.callRoomId, isVideoCall: false, currentReceiverId: "")
        }
    }

    private func avatar(_ m: GroupCallController.Member) -> some View {
        CachedAsyncImage(url: URL(string: m.photo)) { img in
            img.resizable().scaledToFill()
        } placeholder: {
            ZStack {
                Circle().fill(Color(red: 0.13, green: 0.59, blue: 0.95))
                Text(String((m.name.isEmpty ? "?" : m.name).prefix(1)).uppercased())
                    .font(.system(size: 36, weight: .semibold, design: .rounded)).foregroundColor(.white)
            }
        }
    }

    private func icon(_ asset: String, _ fallback: String) -> some View {
        Group {
            if let img = UIImage(named: asset) {
                Image(uiImage: img).resizable().renderingMode(.template).frame(width: 28, height: 28).foregroundColor(.white)
            } else {
                Image(systemName: fallback).font(.system(size: 22)).foregroundColor(.white)
            }
        }
    }

    private func labelled<V: View>(_ label: String, @ViewBuilder _ content: () -> V) -> some View {
        VStack(spacing: 12) {
            content()
            Text(label).font(.system(size: 13)).foregroundColor(.white.opacity(0.5))
        }
        .frame(maxWidth: .infinity)
    }

    private func voiceButton(asset: String, fallback: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Circle().fill(on ? Color(hex: Constant.themeColor).opacity(0.7) : Color.white.opacity(0.1))
                    .frame(width: 65, height: 65)
                icon(asset, fallback)
            }
        }
    }

    private func topButton(asset: String, fallback: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Circle().fill(Color.white.opacity(0.1)).frame(width: 44, height: 44)
                if let img = UIImage(named: asset) {
                    Image(uiImage: img).resizable().renderingMode(.template).frame(width: 24, height: 24).foregroundColor(.white)
                } else {
                    Image(systemName: fallback).font(.system(size: 18, weight: .medium)).foregroundColor(.white)
                }
            }
        }
    }

    // MARK: - Video: grid of tiles
    private var videoBody: some View {
        ZStack {
            Color(red: 0.06, green: 0.08, blue: 0.09).ignoresSafeArea()
            VStack(spacing: 8) {
                ZStack(alignment: .leading) {
                    // Back to the app: the call goes on, a bar on the main screen brings it back (Android same)
                    Button { GroupCallPresenter.minimise() } label: {
                        Image(systemName: "chevron.down").foregroundColor(.white).font(.system(size: 18, weight: .semibold))
                            .frame(width: 44, height: 44)
                    }
                    .padding(.leading, 8)
                    .accessibilityLabel("Back to chats")
                    Color.clear.frame(height: 44)
                }
                VStack(spacing: 2) {
                    Text(model.status).foregroundColor(.white).font(.system(size: 15))
                    Text("🔒 End-to-end encrypted").foregroundColor(.white.opacity(0.7)).font(.system(size: 12))
                }
                .padding(.top, 8)
                grid
                controls
            }
        }
        .sheet(isPresented: $model.showAddMember) {
            AddMemberSheet(roomId: model.callRoomId, isVideoCall: model.video, currentReceiverId: "")
        }
    }

    private var grid: some View {
        GeometryReader { geo in
            let n = max(model.members.count, 1)
            let cols = n <= 2 ? 1 : 2
            let rows = Int(ceil(Double(n) / Double(cols)))
            let h = (geo.size.height - CGFloat(rows - 1) * 6) / CGFloat(rows)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: cols), spacing: 6) {
                ForEach(model.members) { m in
                    tile(m).frame(height: h)
                }
            }
        }
        .padding(.horizontal, 6)
    }

    private func tile(_ m: GroupCallController.Member) -> some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 14).fill(Color(red: 0.12, green: 0.15, blue: 0.17))
            if let t = m.video, !m.videoMuted {
                SwiftUIVideoView(t, layoutMode: .fill, mirrorMode: m.id.isEmpty ? .mirror : .off)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            } else {
                CachedAsyncImage(url: URL(string: m.photo)) { img in
                    img.resizable().scaledToFill()
                } placeholder: {
                    Image(systemName: "person.crop.circle.fill").resizable().foregroundColor(.gray)
                }
                .frame(width: 84, height: 84).clipShape(Circle())
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text(m.name.isEmpty ? "Member" : m.name)
                .foregroundColor(.white).font(.system(size: 13)).shadow(radius: 2)
                .padding(10)
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            button(model.micOn ? "mic.fill" : "mic.slash.fill", dim: !model.micOn) { model.toggleMic() }
            if model.video {
                button(model.cameraOn ? "video.fill" : "video.slash.fill", dim: !model.cameraOn) { model.toggleCamera() }
                button("arrow.triangle.2.circlepath.camera.fill", dim: !model.cameraOn) { model.flipCamera() }
            }
            button("speaker.wave.2.fill", dim: !model.speakerOn) { model.toggleSpeaker() }
            button("person.badge.plus", dim: false) { model.showAddMember = true }
            Button { model.leave() } label: {
                Image(systemName: "phone.down.fill").foregroundColor(.white).font(.system(size: 20))
                    .frame(width: 52, height: 52).background(Circle().fill(Color.red))
            }
        }
        .padding(.bottom, 16)
    }

    private func button(_ icon: String, dim: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).foregroundColor(.white).font(.system(size: 18))
                .frame(width: 52, height: 52).background(Circle().fill(Color.white.opacity(0.2)))
                .opacity(dim ? 0.6 : 1)
        }
    }
}

/// Shows the group call above everything in its own window, so it doesn't depend on which
/// sheet or full-screen cover the 1:1 call used (that one is being dismissed at the same time).
/// Whether a group call goes on behind the app (its screen minimised): the main screen shows a bar.
final class GroupCallBarState: ObservableObject {
    static let shared = GroupCallBarState()
    @Published var minimised = false
    @Published var micOn = true
    var video = false
    var startedAt = Date()
}

enum GroupCallPresenter {
    private static var window: UIWindow?
    private static var model: GroupCallController?
    private(set) static var isActive = false

    /// Hide the call screen; the call goes on.
    static func minimise() {
        DispatchQueue.main.async {
            guard let w = window else { return }
            w.isHidden = true
            GroupCallBarState.shared.micOn = model?.micOn ?? true
            GroupCallBarState.shared.minimised = true
        }
    }

    /// Back to the call screen (the bar on the main screen).
    static func restore() {
        DispatchQueue.main.async {
            GroupCallBarState.shared.minimised = false
            window?.isHidden = false
            window?.makeKeyAndVisible()
        }
    }

    static func toggleMic() {
        model?.toggleMic()
        GroupCallBarState.shared.micOn = model?.micOn ?? true
    }

    static func start(callRoomId: String, myPeerId: String, video: Bool, others: [GroupCallPresence.Peer]) {
        DispatchQueue.main.async {
            guard window == nil else { return }
            let model = GroupCallController(callRoomId: callRoomId, myPeerId: myPeerId, video: video, others: others)
            model.onEnd = { dismiss() }
            guard let scene = UIApplication.shared.connectedScenes
                    .compactMap({ $0 as? UIWindowScene })
                    .first(where: { $0.activationState == .foregroundActive })
                    ?? UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
            let w = UIWindow(windowScene: scene)
            w.windowLevel = .alert - 1
            w.rootViewController = UIHostingController(rootView: GroupCallView(model: model))
            w.makeKeyAndVisible()
            window = w
            self.model = model
            GroupCallBarState.shared.video = video
            GroupCallBarState.shared.startedAt = Date()
            GroupCallBarState.shared.minimised = false
            isActive = true
            UIApplication.shared.isIdleTimerDisabled = true
            model.start()
        }
    }

    static func dismiss() {
        DispatchQueue.main.async {
            window?.isHidden = true
            window = nil
            model = nil
            GroupCallBarState.shared.minimised = false
            isActive = false
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}


/// The main screen's bar while a group call goes on behind the app (like ActiveCallBannerView).
struct GroupCallBannerView: View {
    @ObservedObject var state = GroupCallBarState.shared
    @State private var now = Date()
    @State private var pulsing = false
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    private let themeColor = Color(hex: Constant.themeColor)

    private var statusBarHeight: CGFloat {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first?.windows.first?.safeAreaInsets.top ?? 47
    }

    private var elapsed: String {
        let s = max(0, Int(now.timeIntervalSince(state.startedAt)))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    var body: some View {
        Button { GroupCallPresenter.restore() } label: {
            VStack(spacing: 0) {
                Color.clear.frame(height: statusBarHeight)
                HStack(spacing: 12) {
                    ZStack {
                        Circle().fill(Color.green.opacity(0.3)).frame(width: 20, height: 20)
                            .scaleEffect(pulsing ? 1.4 : 1.0).opacity(pulsing ? 0 : 0.6)
                        Circle().fill(Color.green).frame(width: 10, height: 10)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.video ? "Group video call" : "Group voice call")
                            .font(.custom("Inter18pt-SemiBold", size: 14)).foregroundColor(.white).lineLimit(1)
                        Text("Connected · \(elapsed)")
                            .font(.custom("Inter18pt-Medium", size: 11)).foregroundColor(.white.opacity(0.7)).monospacedDigit()
                    }
                    Spacer()
                    Button { GroupCallPresenter.toggleMic() } label: {
                        ZStack {
                            Circle().fill(state.micOn ? Color.white.opacity(0.15) : themeColor.opacity(0.7)).frame(width: 34, height: 34)
                            Image(systemName: state.micOn ? "mic.fill" : "mic.slash.fill").font(.system(size: 14)).foregroundColor(.white)
                        }
                    }
                    .buttonStyle(.plain)
                    Text("RETURN").font(.custom("Inter18pt-Bold", size: 10)).foregroundColor(.white)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Color.white.opacity(0.15)).clipShape(Capsule())
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
            }
            .background(Color(hex: "#011224").overlay(
                LinearGradient(colors: [themeColor.opacity(0.15), Color.clear], startPoint: .leading, endPoint: .trailing)))
        }
        .buttonStyle(.plain)
        .ignoresSafeArea(.container, edges: .top)
        .onReceive(timer) { now = $0 }
        .onAppear { withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) { pulsing = true } }
    }
}
