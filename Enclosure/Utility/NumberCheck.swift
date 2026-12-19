import Foundation

/// Every account has one verified phone number (Dec 2026). Same as Android NumberCheck.
/// - An account without a number (Google/Apple sign-in) must add one before using the app:
///   home presents "Add your phone number", which cannot be skipped.
/// - Like Telegram: when the app was not opened for `awayDays` days, Settings shows a card
///   "Is +91 ... still your number?" (No = Change number, Yes = keep). No code is sent for "Yes".
enum NumberCheck {
    static let awayDays: TimeInterval = 30
    private static let lastOpenKey = "number_check_last_open"
    private static let dueKey = "number_check_due"
    private static var d: UserDefaults { .standard }

    /// The "Add your phone number" screen was opened from home: after the code it closes instead of opening a new home.
    static var fromHome = false
    /// Posted when the number was added from home.
    static let added = Notification.Name("NumberCheckAdded")

    private static var number: String { d.string(forKey: Constant.PHONE_NUMBERKEY) ?? "" }

    /// From get_profile of my own account. True when the account has no number and must add one.
    static func onProfile(_ mobileNo: String) -> Bool {
        let n = mobileNo.trimmingCharacters(in: .whitespaces)
        if n.isEmpty { return true }
        if !number.isEmpty, number != n { d.set(false, forKey: dueKey) }   // number changed
        d.set(n, forKey: Constant.PHONE_NUMBERKEY)
        return false
    }

    /// Home screen, each time it shows: after a long time away the Settings card is due.
    static func onHomeShown() {
        let now = Date().timeIntervalSince1970, last = d.double(forKey: lastOpenKey)
        d.set(now, forKey: lastOpenKey)
        if last > 0, now - last >= awayDays * 86_400, !number.isEmpty { d.set(true, forKey: dueKey) }
    }

    /// True while the Settings card "Is ... still your number?" should show.
    static var isDue: Bool { d.bool(forKey: dueKey) && !number.isEmpty }

    /// "Yes" or "No" on the card.
    static func answered() { d.set(false, forKey: dueKey) }

    /// "+918379887185" -> "+91 83798 87185" (as Android writes it).
    static func pretty(_ e164: String) -> String {
        let digits = e164.filter(\.isNumber)
        if e164.hasPrefix("+91"), digits.count == 12 {
            let n = Array(digits.dropFirst(2))
            return "+91 " + String(n[0..<5]) + " " + String(n[5...])
        }
        if e164.hasPrefix("+1"), digits.count == 11 {
            let n = Array(digits.dropFirst(1))
            return "+1 " + String(n[0..<3]) + "-" + String(n[3..<6]) + "-" + String(n[6...])
        }
        return e164
    }
}
