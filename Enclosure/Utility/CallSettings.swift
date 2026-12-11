import Foundation

/// Incoming call settings (profile: Audio call / Video call), kept on the server (call_settings, server/php-calls) so
/// they survive a reinstall and a new phone, and so the server sends no call push the person turned off (the caller
/// gets a decline at once). The phone keeps a copy for its own checks. Same as Android Utils/CallSettings.java.
enum CallSettings {
    /// A switch changed: save it on the server.
    static func save(voice: Bool? = nil, video: Bool? = nil) {
        var f: [String: String] = [:]
        if let voice = voice { f["voice"] = voice ? "1" : "0" }
        if let video = video { f["video"] = video ? "1" : "0" }
        post(f, done: nil)
    }

    /// At start: the server's settings win. done(voice, video) on the main thread.
    static func sync(done: @escaping (Bool, Bool) -> Void) { post([:], done: done) }

    /// The phone's copy (also read by the VoIP and notification code through the app group).
    static func keep(voice: Bool, video: Bool) {
        UserDefaults.standard.set(voice ? Constant.voiceRadioKey : "", forKey: Constant.voiceRadioKey)
        UserDefaults.standard.set(video ? Constant.videoRadioKey : "", forKey: Constant.videoRadioKey)
        let shared = UserDefaults(suiteName: "group.com.enclosure.data")
        shared?.set(voice, forKey: Constant.voiceRadioKey)
        shared?.set(video, forKey: Constant.videoRadioKey)
    }

    private static func post(_ fields: [String: String], done: ((Bool, Bool) -> Void)?) {
        guard !ApiAuth.token.isEmpty, let url = URL(string: Constant.baseURL + "call_settings") else { return }
        var f = fields; f["uid"] = UserDefaults.standard.string(forKey: Constant.UID_KEY) ?? ""
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.addEnclosureSession()
        req.httpBody = f.map { "\($0.key)=\($0.value)" }.joined(separator: "&").data(using: .utf8)
        URLSession.shared.dataTask(with: req) { data, _, _ in
            guard let data = data, let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (j["success"] as? String) == "1" else { return }
            let voice = (j["voice"] as? String) != "0", video = (j["video"] as? String) != "0"
            keep(voice: voice, video: video)
            if let done = done { DispatchQueue.main.async { done(voice, video) } }
        }.resume()
    }
}
