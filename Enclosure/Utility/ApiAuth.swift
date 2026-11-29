import Foundation
import Alamofire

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
