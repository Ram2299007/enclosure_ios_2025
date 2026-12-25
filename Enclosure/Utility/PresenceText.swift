import Foundation

/// Chat header line for online / last seen (InboxClient presence), same words as Android and
/// Enclosure Web: "online", "last seen today at 10:30 am", "last seen yesterday at …",
/// "last seen 12 Dec at …". Empty when there is nothing to show (privacy, a block, never seen).
enum PresenceText {
    static func of(online: Bool, last: Int64, now: Date = Date()) -> String {
        if online { return "online" }
        guard last > 0 else { return "" }
        let d = Date(timeIntervalSince1970: TimeInterval(last) / 1000)
        let tf = DateFormatter()
        tf.timeStyle = .short
        tf.dateStyle = .none
        let time = tf.string(from: d).lowercased()
        let cal = Calendar.current
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: now)).day ?? 0
        if days <= 0 { return "last seen today at \(time)" }
        if days == 1 { return "last seen yesterday at \(time)" }
        let df = DateFormatter()
        df.setLocalizedDateFormatFromTemplate(days < 300 ? "d MMM" : "d MMM yyyy")
        return "last seen \(df.string(from: d)) at \(time)"
    }
}
