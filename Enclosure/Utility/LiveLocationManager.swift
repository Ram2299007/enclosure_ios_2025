import Foundation
import CoreLocation

/// Live location, like WhatsApp: while a share runs (15 min / 1 hour / 8 hours) this follows the phone (also in the
/// background, with the blue location pill) and changes the live-location message in the chat. Each change is an
/// end-to-end encrypted "edit" event with live=true; the realtime server only passes it on and never sees where you
/// are. "Stop sharing" ends it at once; at the end time it just stops. Same as Android LiveLocationService.
/// iOS: starting a share is off for now (LocationPanelView.liveSharingEnabled, no "location" background mode since
/// App Review 2.5.4, Dec 2026); this stays for later and still ends shares started before.
final class LiveLocationManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = LiveLocationManager()

    private struct Share: Codable {
        var chat: String
        var id: String
        var until: Int64
        var comment: String
        var lat: Double
        var lng: Double
    }

    private let defaultsKey = "liveLocationShares"
    private let manager = CLLocationManager()
    private var lastSent = Date.distantPast
    private var lastLoc: CLLocation?
    private var timer: Timer?
    /// Set just before the live message is sent; the send path hands over its new message id (claim).
    private var pending: (text: String, chat: String, until: Int64, comment: String, coordinate: CLLocationCoordinate2D)?

    @Published private(set) var sharingIds: Set<String> = []

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 15
        manager.pausesLocationUpdatesAutomatically = false
        refreshIds()
    }

    private static var nowMs: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    private var shares: [Share] {
        get {
            guard let d = UserDefaults.standard.data(forKey: defaultsKey),
                  let all = try? JSONDecoder().decode([Share].self, from: d) else { return [] }
            return all
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: defaultsKey)
            refreshIds()
        }
    }

    private var activeShares: [Share] {
        let now = Self.nowMs
        let all = shares, keep = all.filter { $0.until > now }
        if keep.count != all.count { shares = keep }
        return keep
    }

    private func refreshIds() {
        let ids = Set(shares.filter { $0.until > Self.nowMs }.map { $0.id })
        if Thread.isMainThread { sharingIds = ids } else { DispatchQueue.main.async { self.sharingIds = ids } }
    }

    func isSharing(_ modelId: String) -> Bool { sharingIds.contains(modelId) }

    // MARK: start / stop

    /// Called before the live message goes through the normal send path.
    func prepare(text: String, chat: String, until: Int64, comment: String, coordinate: CLLocationCoordinate2D) {
        pending = (text, chat, until, comment, coordinate)
    }

    /// From the send path: the message with this text got this id. Starts sharing when it is the prepared one.
    func claim(text: String, modelId: String) {
        DispatchQueue.main.async {
            guard let p = self.pending, p.text == text else { return }
            self.pending = nil
            var all = self.activeShares
            all.append(Share(chat: p.chat, id: modelId, until: p.until, comment: p.comment,
                             lat: p.coordinate.latitude, lng: p.coordinate.longitude))
            self.shares = all
            self.resume()
        }
    }

    /// Follows the phone while any share runs (also after the app was restarted).
    func resume() {
        guard !activeShares.isEmpty else { halt(); return }
        let status = manager.authorizationStatus
        guard status == .authorizedWhenInUse || status == .authorizedAlways else { return }
        if Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes").flatMap({ $0 as? [String] })?.contains("location") == true {
            manager.allowsBackgroundLocationUpdates = true
            manager.showsBackgroundLocationIndicator = true
        }
        manager.startUpdatingLocation()
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                guard let self else { return }
                if self.activeShares.isEmpty { self.halt() } else { self.refreshIds() }
            }
        }
    }

    /// Stop sharing one live location now (nil = all): the message on both phones says "Live location ended".
    func stop(_ modelId: String?) {
        var keep: [Share] = []
        for s in shares {
            if modelId == nil || s.id == modelId {
                push(s, text: LocationBubble.liveText(CLLocationCoordinate2D(latitude: s.lat, longitude: s.lng), until: 0, comment: s.comment))
            } else {
                keep.append(s)
            }
        }
        shares = keep
        if activeShares.isEmpty { halt() }
    }

    private func halt() {
        manager.stopUpdatingLocation()
        if manager.allowsBackgroundLocationUpdates { manager.allowsBackgroundLocationUpdates = false }
        timer?.invalidate()
        timer = nil
        refreshIds()
    }

    /// New text for one share: my own copy, the other phone, the open chat.
    private func push(_ s: Share, text: String) {
        LocalMessageStore.shared.setLiveText(chatUid: s.chat, modelId: s.id, text: text)
        InboxClient.shared.sendEvent(to: s.chat, kind: "edit", body: ["modelId": s.id, "message": text, "live": true])
        NotificationCenter.default.post(name: .inboxUpdated, object: nil, userInfo: ["chatUids": [s.chat], "changed": [s.id]])
    }

    // MARK: CLLocationManagerDelegate

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last, loc.horizontalAccuracy >= 0 else { return }
        let moved = lastLoc.map { loc.distance(from: $0) >= 15 } ?? true
        guard moved, Date().timeIntervalSince(lastSent) >= 20 else { return }
        lastSent = Date()
        lastLoc = loc
        var all = activeShares
        guard !all.isEmpty else { halt(); return }
        for i in all.indices {
            all[i].lat = loc.coordinate.latitude
            all[i].lng = loc.coordinate.longitude
            push(all[i], text: LocationBubble.liveText(loc.coordinate, until: all[i].until, comment: all[i].comment))
        }
        shares = all
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if !activeShares.isEmpty { resume() }
    }
}
