import Foundation
import FirebaseAuth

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
    static func sendVoip(token: String, payload: [String: Any], completion: ((Int, String) -> Void)? = nil) {
        post("voip", body: ["token": token, "payload": payload], completion: completion)
    }

    private static func post(_ path: String, body: [String: Any], completion: ((Int, String) -> Void)?) {
        let finish: (Int, String) -> Void = { status, text in completion?(status, text) }
        guard let url = URL(string: base + path),
              let data = try? JSONSerialization.data(withJSONObject: body) else {
            return finish(-1, "bad request")
        }
        func send(_ user: User) {
            user.getIDToken { token, _ in
                guard let token = token else { return finish(-1, "no id token") }
                var request = URLRequest(url: url, timeoutInterval: 20)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                request.httpBody = data
                URLSession.shared.dataTask(with: request) { data, response, error in
                    let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                    let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? (error?.localizedDescription ?? "")
                    if !(200..<300).contains(status) { print("⚠️ [PushRelay] \(path) HTTP \(status) \(text)") }
                    finish(status, text)
                }.resume()
            }
        }
        if let user = Auth.auth().currentUser {
            send(user)
        } else {
            Auth.auth().signInAnonymously { result, _ in
                guard let user = result?.user else { return finish(-1, "not signed in") }
                send(user)
            }
        }
    }
}
