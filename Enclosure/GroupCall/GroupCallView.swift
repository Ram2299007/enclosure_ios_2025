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
    }

    func start() {
        presence.onPeers = { [weak self] peers in
            guard let self = self else { return }
            for p in peers where !p.uid.isEmpty && (self.people[p.uid]?.name ?? "").isEmpty {
                self.people[p.uid] = (p.name, p.photo)
                if let i = self.members.firstIndex(where: { $0.id == p.uid }) {
                    self.members[i].name = p.name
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

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.08, blue: 0.09).ignoresSafeArea()
            VStack(spacing: 8) {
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
enum GroupCallPresenter {
    private static var window: UIWindow?
    private(set) static var isActive = false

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
            isActive = true
            UIApplication.shared.isIdleTimerDisabled = true
            model.start()
        }
    }

    static func dismiss() {
        DispatchQueue.main.async {
            window?.isHidden = true
            window = nil
            isActive = false
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}
