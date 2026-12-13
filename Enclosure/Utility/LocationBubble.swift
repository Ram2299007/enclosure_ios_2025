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
}

/// The map + title shown in the bubble.
struct LocationBubbleView: View {
    let text: String
    let coordinate: CLLocationCoordinate2D
    let textColor: Color
    @State private var image: UIImage?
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
            Text(LocationBubble.title(text))
                .font(.custom("Inter18pt-Regular", size: 15))
                .fontWeight(.light)
                .foregroundColor(textColor)
                .padding(.horizontal, 12)
                .padding(.top, 5)
                .padding(.bottom, 6)
        }
        .clipShape(RoundedRectangle(cornerRadius: 20))   // map edge to edge on top, like a photo with a caption
        .contentShape(Rectangle())
        .onTapGesture { LocationBubble.open(coordinate) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Location. Tap to open in Maps")
        .accessibilityAddTraits(.isButton)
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
