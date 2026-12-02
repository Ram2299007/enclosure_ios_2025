import Foundation

/// Server-wide "fresh start" for chats. The server publishes chat_reset_at (ms); when it is
/// newer than the last reset this phone applied, the phone deletes its chat history, cached
/// chat/group/call lists, pending messages and downloaded chat media. Login, contacts and
/// profile stay.
enum ChatReset {
    private static let url = URL(string: "https://confidential.enclosuremessenger.com/chat_reset.json")!
    private static let appliedKey = "chat_reset_applied_at"
    private static var running = false

    /// Safe to call on every launch / foreground.
    static func check() {
        if running { return }
        running = true
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: request) { data, _, _ in
            defer { running = false }
            guard let data = data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            // #21: server switch: only end-to-end sealed call pushes ring (see E2EPush.requireSealedCalls)
            UserDefaults.standard.set((obj["require_sealed_calls"] as? Bool) ?? false, forKey: E2EPush.requireSealedCallsKey)
            guard let resetAt = (obj["chat_reset_at"] as? NSNumber)?.int64Value else { return }
            let applied = Int64(UserDefaults.standard.integer(forKey: appliedKey))
            guard resetAt > applied else { return }
            wipe()
            UserDefaults.standard.set(Int(resetAt), forKey: appliedKey)
            NSLog("🧹 [ChatReset] Chats reset to \(resetAt)")
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .inboxUpdated, object: nil, userInfo: ["kind": "reset"])
            }
        }.resume()
    }

    private static func wipe() {
        LocalMessageStore.shared.clearAll()
        DatabaseHelper.shared.deleteAllPendingEverywhere()
        ChatCacheManager.shared.cacheChats([])
        CallCacheManager.shared.cacheGroupMessages([])
        CallCacheManager.shared.cacheCallLogs([], type: .voice)
        CallCacheManager.shared.cacheCallLogs([], type: .video)
        if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            try? FileManager.default.removeItem(at: docs.appendingPathComponent("Enclosure/Media"))
        }
    }
}
