import SwiftUI
import MapKit

/// Location messages ("📍 My location\nhttps://maps.google.com/?q=lat,lng", from LocationShare) show a small map
/// with a pin in the chat bubble, like WhatsApp. Tap opens Google Maps (or Apple Maps when Google Maps is not
/// installed). The message stays a normal end-to-end encrypted text, so older versions still show the link.
/// Uses Apple MapKit snapshots (free, no key). Same as Android LocationBubble.
enum LocationBubble {
    private static let regex = try! NSRegularExpression(pattern: #"https://maps\.google\.com/\?q=(-?\d{1,2}(?:\.\d+)?),(-?\d{1,3}(?:\.\d+)?)"#)

    /// Coordinates of a location message, or nil when the text is not one.
    static func coordinate(_ text: String) -> CLLocationCoordinate2D? {
        guard text.hasPrefix("📍") else { return nil }
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              let lat = Double(ns.substring(with: m.range(at: 1))),
              let lng = Double(ns.substring(with: m.range(at: 2))),
              abs(lat) <= 90, abs(lng) <= 180 else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lng)
    }

    /// Title line of the message ("📍 My location").
    static func title(_ text: String) -> String {
        String(text.split(separator: "\n", maxSplits: 1).first ?? "").trimmingCharacters(in: .whitespaces)
    }

    static func open(_ c: CLLocationCoordinate2D) {
        let q = String(format: "%.6f,%.6f", c.latitude, c.longitude)
        if let app = URL(string: "comgooglemaps://?q=\(q)&center=\(q)"), UIApplication.shared.canOpenURL(app) {
            UIApplication.shared.open(app)
        } else if let web = URL(string: "https://www.google.com/maps/search/?api=1&query=\(q)") {
            UIApplication.shared.open(web)
        }
    }

    fileprivate static let cache = NSCache<NSString, UIImage>()

    // MARK: live location: "📍 Live location\n<map link>\nlive:<until ms | ended>[\ncomment]"
    // The sender's phone changes the text (end-to-end encrypted "edit" with live=true) as it moves.
    static let liveTitle = "📍 Live location"
    private static let liveRegex = try! NSRegularExpression(pattern: #"\nlive:(\d+|ended)"#)

    static func liveText(_ c: CLLocationCoordinate2D, until: Int64, comment: String) -> String {
        let note = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(format: "%@\nhttps://maps.google.com/?q=%.6f,%.6f\nlive:%@", liveTitle, c.latitude, c.longitude,
                      until > 0 ? String(until) : "ended") + (note.isEmpty ? "" : "\n" + note)
    }

    private static func liveMatch(_ text: String) -> NSTextCheckingResult? {
        guard text.hasPrefix(liveTitle) else { return nil }
        return liveRegex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }

    static func isLive(_ text: String) -> Bool { liveMatch(text) != nil }

    /// End time (ms) of a live location, 0 when stopped, -1 when not one.
    static func liveUntil(_ text: String) -> Int64 {
        guard let m = liveMatch(text) else { return -1 }
        let v = (text as NSString).substring(with: m.range(at: 1))
        return v == "ended" ? 0 : (Int64(v) ?? 0)
    }

    static func liveActive(_ text: String) -> Bool { liveUntil(text) > Int64(Date().timeIntervalSince1970 * 1000) }

    static func liveComment(_ text: String) -> String {
        guard let m = liveMatch(text) else { return "" }
        let end = m.range.location + m.range.length
        return (text as NSString).substring(from: end).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Caption under the map: "Live until 3:45 PM" / "Live location ended", then the comment.
    static func caption(_ text: String) -> String {
        guard isLive(text) else { return title(text) }
        let until = liveUntil(text)
        let line: String
        if until > Int64(Date().timeIntervalSince1970 * 1000) {
            let f = DateFormatter(); f.timeStyle = .short; f.dateStyle = .none
            line = "📍 Live until " + f.string(from: Date(timeIntervalSince1970: TimeInterval(until) / 1000))
        } else {
            line = "📍 Live location ended"
        }
        let note = liveComment(text)
        return note.isEmpty ? line : line + "\n" + note
    }

    /// Short label for previews (reply bar, quotes, chat list).
    static func label(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix(liveTitle) { return liveTitle }
        if (t.hasPrefix("📞 ") || t.hasPrefix("📹 ")) && t.contains(" call\n") { return CallEvents.preview(t) }   // a call in the chat
        if t.hasPrefix("📍 My location") || (t.hasPrefix("📍") && t.contains("maps.google.com")) { return "📍 Location" }
        return text
    }
}

/// The map + title shown in the bubble.
struct LocationBubbleView: View {
    let text: String
    let coordinate: CLLocationCoordinate2D
    let textColor: Color
    /// My own live location: shows "Stop sharing" while it runs.
    var modelId: String? = nil
    @State private var image: UIImage?
    @ObservedObject private var live = LiveLocationManager.shared
    @Environment(\.colorScheme) private var scheme

    private let size = CGSize(width: 240, height: 150)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                    Image(systemName: "mappin.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.white, .red)
                        .shadow(radius: 2)
                        .offset(y: -12)
                } else {
                    Color(white: 0.2)
                    ProgressView()
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture { LocationBubble.open(coordinate) }
            Text(LocationBubble.caption(text))
                .font(.custom("Inter18pt-Regular", size: 15))
                .fontWeight(.light)
                .foregroundColor(textColor)
                .padding(.horizontal, 12)
                .padding(.top, 5)
                .padding(.bottom, 6)
                .fixedSize(horizontal: false, vertical: true)
            if let id = modelId, LocationBubble.liveActive(text), live.isSharing(id) {
                Button { live.stop(id) } label: {
                    Text("Stop sharing").font(.system(size: 15, weight: .bold)).foregroundColor(Color(red: 0.9, green: 0.22, blue: 0.21))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 12).padding(.bottom, 8)
            }
        }
        .frame(width: size.width, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: 20))   // map edge to edge on top, like a photo with a caption
        .accessibilityElement(children: .combine)
        .accessibilityLabel(LocationBubble.isLive(text) ? LocationBubble.caption(text) : "Location. Tap to open in Maps")
        .task(id: "\(coordinate.latitude),\(coordinate.longitude),\(scheme == .dark)") { await load() }
    }

    private func load() async {
        let key = "\(coordinate.latitude),\(coordinate.longitude),\(scheme == .dark)" as NSString
        if let hit = LocationBubble.cache.object(forKey: key) { image = hit; return }
        let o = MKMapSnapshotter.Options()
        o.region = MKCoordinateRegion(center: coordinate, latitudinalMeters: 600, longitudinalMeters: 600)
        o.size = size
        o.traitCollection = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        if let shot = try? await MKMapSnapshotter(options: o).start() {
            LocationBubble.cache.setObject(shot.image, forKey: key)
            image = shot.image
        }
    }
}
