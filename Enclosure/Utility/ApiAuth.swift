import Foundation
import Alamofire
import UIKit

/// #17a: every call to the PHP API carries the login session token, so the server can tell
/// who is calling instead of trusting the uid in the request body. Sent only to the API host.
enum ApiAuth {
    static let header = "X-Enclosure-Session"
    static let apiHost = "confidential.enclosuremessenger.com"

    static var token: String { UserDefaults.standard.string(forKey: "SESSION_TOKEN") ?? "" }

    static func applies(to url: URL?) -> Bool { url?.host == apiHost && !token.isEmpty }
}

/// Alamofire: adds the session header to API requests.
final class ApiAuthAdapter: RequestInterceptor {
    func adapt(_ urlRequest: URLRequest, for session: Session,
               completion: @escaping (Result<URLRequest, Error>) -> Void) {
        var request = urlRequest
        request.addEnclosureSession()
        completion(.success(request))
    }
}

/// Use instead of `AF` for the PHP API.
let EnclosureAF = Session(interceptor: ApiAuthAdapter())

extension URLRequest {
    /// Adds the session header when this request goes to the PHP API.
    mutating func addEnclosureSession() {
        if ApiAuth.applies(to: url) { setValue(ApiAuth.token, forHTTPHeaderField: ApiAuth.header) }
    }
}

/// #12: chat history comes back with an iCloud/device backup (Application Support), but the
/// login must not: like Android (backup_rules.xml keeps only local_messages.db), a phone set
/// up from a backup asks for the OTP again. UserDefaults are in the backup, the vendor id is
/// not (each device has its own), so a different id means the data came from another device.
enum SessionGuard {
    static let deviceKey = "SESSION_DEVICE_ID"

    /// Call first thing at launch.
    static func check() {
        let d = UserDefaults.standard
        guard let current = UIDevice.current.identifierForVendor?.uuidString else { return }
        guard let stored = d.string(forKey: deviceKey) else {
            d.set(current, forKey: deviceKey)   // first launch with this check: this phone
            return
        }
        guard stored != current else { return }
        NSLog("🔐 [Session] app data restored from another device: OTP login needed")
        d.removeObject(forKey: "SESSION_TOKEN")
        d.removeObject(forKey: Constant.loggedInKey)
        d.set(current, forKey: deviceKey)
    }
}

