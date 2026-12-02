import Foundation

/// Sends pushes through the call server (turn.enclosuremessenger.com/api/push/*), which
/// holds the Firebase and APNs keys. The app used to carry those keys and call FCM/APNs
/// itself, so anyone unpacking it could act as the Firebase admin. Same as Android PushRelay.
enum PushRelay {
    private static let base = "https://turn.enclosuremessenger.com/api/push/"

    /// FCM v1 request body: ["message": ["token": ..., ...]]. Completion: (HTTP status, body).
    static func sendFcm(_ body: [String: Any], completion: ((Int, String) -> Void)? = nil) {
        post("fcm", body: body, completion: completion)
    }

    /// iOS VoIP push; the server tries production APNs, then sandbox.
    static func sendVoip(token: String, payload: [String: Any], toUid: String? = nil,
                         completion: ((Int, String) -> Void)? = nil) {
        var body: [String: Any] = ["token": token, "payload": payload]
        if let toUid = toUid, !toUid.isEmpty { body["to_uid"] = toUid }   // #20: server finds the token
        post("voip", body: body, completion: completion)
    }

    private static func post(_ path: String, body: [String: Any], completion: ((Int, String) -> Void)?) {
        let finish: (Int, String) -> Void = { status, text in completion?(status, text) }
        guard let url = URL(string: base + path),
              let data = try? JSONSerialization.data(withJSONObject: body) else {
            return finish(-1, "bad request")
        }
        // #17e: authenticated with the login session token (no Firebase login needed)
        func send() {
            do {
                let token = ApiAuth.token
                guard !token.isEmpty else { return finish(-1, "not logged in") }
                var request = URLRequest(url: url, timeoutInterval: 20)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.setValue(token, forHTTPHeaderField: ApiAuth.header)
                request.httpBody = data
                URLSession.shared.dataTask(with: request) { data, response, error in
                    let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                    let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? (error?.localizedDescription ?? "")
                    if !(200..<300).contains(status) { print("⚠️ [PushRelay] \(path) HTTP \(status) \(text)") }
                    finish(status, text)
                }.resume()
            }
        }
        send()
    }
}
