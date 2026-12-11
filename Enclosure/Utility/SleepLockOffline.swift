import Foundation

/// Sleep Lock without internet: the dial opens with the code this phone knows ("lockKey", set when the code was set;
/// none = 360), with the same wrong-try waits as the server (5 → 1 minute, 10 → 5 minutes, 15+ → 30 minutes).
/// Changing the code still needs the server. Same as Android Utils/SleepLockOffline.java.
enum SleepLockOffline {
    private static let fails = "lockOfflineFails", wait = "lockOfflineWaitUntil"

    /// A right code (server or here): the counters start again.
    static func rightCode() {
        UserDefaults.standard.set(0, forKey: fails)
        UserDefaults.standard.set(0.0, forKey: wait)
    }

    /// (opened, message); the message on success is "Screen unlocked !" like the server's.
    static func open(pin: String) -> (Bool, String) {
        let d = UserDefaults.standard, now = Date().timeIntervalSince1970
        let until = d.double(forKey: wait)
        if until > now {
            let min = max(1, Int(ceil((until - now) / 60)))
            return (false, "Too many wrong tries. Try again in \(min) minute\(min > 1 ? "s" : "").")
        }
        let key = d.string(forKey: "lockKey") ?? "0"
        if key == "0" ? pin == "360" : key == pin {
            rightCode()
            return (true, "Screen unlocked !")
        }
        let n = d.integer(forKey: fails) + 1
        let w: Double = n >= 15 ? 1800 : (n >= 10 ? 300 : (n >= 5 ? 60 : 0))
        let waitNow = (w > 0 && n % 5 == 0) || n > 15
        d.set(n, forKey: fails)
        d.set(waitNow ? now + w : 0, forKey: wait)
        if waitNow { return (false, "Too many wrong tries. Try again in \(Int(w / 60)) minute\(w > 60 ? "s" : "").") }
        let left = 5 - (n % 5)
        return (false, "Wrong code. \(left) tr\(left == 1 ? "y" : "ies") left before a short wait.")
    }
}
