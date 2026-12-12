import CoreLocation

/// Share my current location in a chat, like WhatsApp: asks for permission once, finds where the phone is, and hands
/// back a text message with a map link (it opens in Maps on both phones, and the link preview shows it). No map key.
/// Same as Android Utils/LocationShare.java.
final class LocationShare: NSObject, CLLocationManagerDelegate {
    static let shared = LocationShare()
    private let manager = CLLocationManager()
    private var done: ((Result<(text: String, accuracy: Int), Error>) -> Void)?

    enum Failure: LocalizedError {
        case denied, notFound
        var errorDescription: String? {
            self == .denied ? "Allow location for Enclosure in Settings to share where you are."
                            : "Couldn't find your location. Please try again."
        }
    }

    private override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
    }

    func locate(_ completion: @escaping (Result<(text: String, accuracy: Int), Error>) -> Void) {
        done = completion
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()   // continues in the delegate
        case .denied, .restricted: finish(.failure(Failure.denied))
        default: manager.requestLocation()
        }
    }

    private func finish(_ r: Result<(text: String, accuracy: Int), Error>) {
        let d = done; done = nil
        DispatchQueue.main.async { d?(r) }
    }

    func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        guard done != nil else { return }
        switch m.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways: m.requestLocation()
        case .denied, .restricted: finish(.failure(Failure.denied))
        default: break
        }
    }

    func locationManager(_ m: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let l = locations.last else { return finish(.failure(Failure.notFound)) }
        let text = String(format: "📍 My location\nhttps://maps.google.com/?q=%.6f,%.6f", l.coordinate.latitude, l.coordinate.longitude)
        finish(.success((text, Int(l.horizontalAccuracy.rounded()))))
    }

    func locationManager(_ m: CLLocationManager, didFailWithError error: Error) { finish(.failure(Failure.notFound)) }
}
