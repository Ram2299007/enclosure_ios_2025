import SwiftUI
import MapKit

/// Location panel like WhatsApp: map of where you are, then "Share live location" (choose 15 minutes, 1 hour or
/// 8 hours, add a comment) or "Send your current location". Same as Android LocationPanel.
struct LocationPanelView: View {
    let text: String
    let accuracy: Int
    let onSendCurrent: () -> Void
    /// "Share live location": minutes and the comment.
    var onSendLive: ((Int, String) -> Void)? = nil
    let onClose: () -> Void

    /// Turn on again together with the "location" background mode in Info.plist.
    static let liveSharingEnabled = false
    static let liveChoices: [(minutes: Int, label: String)] = [(15, "15 minutes"), (60, "1 hour"), (480, "8 hours")]
    private let live = Color(red: 0.145, green: 0.702, blue: 0.353)
    private let theme = Color(red: 0, green: 0.64, blue: 0.91)

    @State private var choosingLive = false
    @State private var minutes = 60
    @State private var comment = ""
    @State private var mapImage: UIImage?
    @State private var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Send location")
                .font(.system(size: 18, weight: .bold))
                .padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 12)
            map
            if choosingLive { liveChooser } else { choices }
            if let note {
                Text(note).font(.footnote).foregroundColor(.secondary).padding(.horizontal, 20).padding(.top, 8)
            }
            Spacer(minLength: 0)
        }
        .task { await loadMap() }
    }

    private var map: some View {
        ZStack {
            if let mapImage {
                Image(uiImage: mapImage).resizable().scaledToFill()
                Image(systemName: "mappin.circle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(.white, .red)
                    .shadow(radius: 2)
            } else {
                Color(white: 0.9)
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 200)
        .clipped()
    }

    private var choices: some View {
        VStack(spacing: 0) {
            // Sharing live location is off on iOS for now (no "location" background mode, App Review 2.5.4,
            // Dec 2026); the code stays for later. Live locations from Android still show in the chat.
            if Self.liveSharingEnabled {
                row(icon: "dot.radiowaves.left.and.right", color: live, title: "Share live location",
                    sub: "Your contact sees where you are as you move") { withAnimation { choosingLive = true } }
            }
            row(icon: "mappin", color: theme, title: "Send your current location",
                sub: "Accurate to \(accuracy) metres", action: onSendCurrent)
        }
    }

    private var liveChooser: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Share live location for").font(.system(size: 15, weight: .bold))
            Picker("Share live location for", selection: $minutes) {
                ForEach(Self.liveChoices, id: \.minutes) { Text($0.label).tag($0.minutes) }
            }
            .pickerStyle(.segmented)
            TextField("Add comment…", text: $comment)
                .textFieldStyle(.roundedBorder)
            Button {
                if let onSendLive { onSendLive(minutes, comment) } else { note = "Live location can't be shared from here" }
            } label: {
                Text("Send").font(.system(size: 16, weight: .bold)).foregroundColor(.white)
                    .frame(maxWidth: .infinity).frame(height: 48)
                    .background(Capsule().fill(live))
            }
        }
        .padding(.horizontal, 20).padding(.top, 14)
    }

    private func row(icon: String, color: Color, title: String, sub: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: icon).font(.system(size: 18, weight: .semibold)).foregroundColor(.white)
                    .frame(width: 44, height: 44).background(Circle().fill(color))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 16, weight: .bold)).foregroundColor(.primary)
                    Text(sub).font(.system(size: 13)).foregroundColor(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func loadMap() async {
        guard let c = LocationBubble.coordinate(text) else { return }
        let o = MKMapSnapshotter.Options()
        o.region = MKCoordinateRegion(center: c, latitudinalMeters: 500, longitudinalMeters: 500)
        o.size = CGSize(width: UIScreen.main.bounds.width, height: 200)
        if let shot = try? await MKMapSnapshotter(options: o).start() { mapImage = shot.image }
    }
}

/// Medium-height sheet on iOS 16+, full sheet on older versions.
struct HalfSheet: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.presentationDetents([.height(470), .large]).presentationDragIndicator(.visible)
        } else {
            content
        }
    }
}
