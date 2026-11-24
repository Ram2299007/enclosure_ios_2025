import Foundation
import FirebaseAuth
import WebRTC

/// Supplies TURN credentials for calls.
///
/// Credentials come from the call server (Oracle) at `apiURL`, which checks the user's
/// Firebase ID token and returns either time-limited credentials or, during the migration,
/// the static coturn user. They are fetched ahead of time with `prefetch()` and cached, so
/// `iceServers()` never blocks call setup. With nothing usable cached, the built-in fallback
/// is used, so calls work exactly as before if the API is unreachable.
///
/// TURN stays a fallback: ICE still prefers host and STUN candidates.
enum TurnCredentialsProvider {

    private static let apiURL = URL(string: "https://turn.enclosuremessenger.com/api/turn-credentials")!
    private static let cacheKeyJSON = "turn_credentials.ice_server_json"
    private static let cacheKeyExpiresAt = "turn_credentials.expires_at"
    /// Only use cached credentials with at least this much life left, so a long call
    /// started on them can still refresh its TURN allocation.
    private static let minRemaining: TimeInterval = 2 * 3600

    private static let stunURL = "stun:turn.enclosuremessenger.com:3478"
    private static let fallbackTurnURLs = [
        "turn:turn.enclosuremessenger.com:3478?transport=udp",
        "turn:turn.enclosuremessenger.com:3478?transport=tcp",
        "turns:turn.enclosuremessenger.com:5349?transport=tcp",
    ]
    // Kept only for when the API cannot be reached; remove once the server switches
    // to time-limited credentials (CRED_MODE=rest).
    private static let fallbackUsername = "efWBBHBEBKZEFW8XHM"
    private static let fallbackCredential = "7Dn4xMUvLCGCnMBL"

    private static let lock = NSLock()
    private static var inFlight = false

    private struct CachedServer: Codable {
        let urls: [String]
        let username: String
        let credential: String
    }

    private struct Response: Decodable {
        let ttl: Double
        let iceServers: [CachedServer]
    }

    /// Fetch fresh credentials in the background unless the cache is still good.
    static func prefetch() {
        if readCached() != nil { return }
        lock.lock()
        if inFlight { lock.unlock(); return }
        inFlight = true
        lock.unlock()

        func finish() {
            lock.lock(); inFlight = false; lock.unlock()
        }

        guard let user = Auth.auth().currentUser else {
            NSLog("⚠️ [TurnCredentials] No Firebase user; using fallback TURN credentials")
            finish()
            return
        }
        user.getIDToken { token, error in
            guard let token = token, error == nil else {
                NSLog("⚠️ [TurnCredentials] Could not get Firebase ID token: \(error?.localizedDescription ?? "nil")")
                finish()
                return
            }
            var request = URLRequest(url: apiURL, timeoutInterval: 8)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            URLSession.shared.dataTask(with: request) { data, response, error in
                defer { finish() }
                guard error == nil,
                      let http = response as? HTTPURLResponse, http.statusCode == 200,
                      let data = data,
                      let decoded = try? JSONDecoder().decode(Response.self, from: data),
                      let server = decoded.iceServers.first,
                      let encoded = try? JSONEncoder().encode(server) else {
                    let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                    NSLog("⚠️ [TurnCredentials] Request failed (HTTP \(code)): \(error?.localizedDescription ?? "")")
                    return
                }
                let defaults = UserDefaults.standard
                defaults.set(encoded, forKey: cacheKeyJSON)
                defaults.set(Date().addingTimeInterval(decoded.ttl).timeIntervalSince1970, forKey: cacheKeyExpiresAt)
                NSLog("✅ [TurnCredentials] TURN credentials cached for \(Int(decoded.ttl))s")
            }.resume()
        }
    }

    /// ICE servers for a new peer connection. Never blocks; falls back to built-in credentials.
    static func iceServers() -> [RTCIceServer] {
        var servers = [RTCIceServer(urlStrings: [stunURL])]
        if let cached = readCached() {
            servers.append(RTCIceServer(urlStrings: cached.urls, username: cached.username, credential: cached.credential))
            return servers
        }
        prefetch() // refresh for the next call
        servers.append(RTCIceServer(urlStrings: fallbackTurnURLs, username: fallbackUsername, credential: fallbackCredential))
        return servers
    }

    private static func readCached() -> CachedServer? {
        let defaults = UserDefaults.standard
        let expiresAt = defaults.double(forKey: cacheKeyExpiresAt)
        guard expiresAt - Date().timeIntervalSince1970 >= minRemaining,
              let data = defaults.data(forKey: cacheKeyJSON) else { return nil }
        return try? JSONDecoder().decode(CachedServer.self, from: data)
    }
}
