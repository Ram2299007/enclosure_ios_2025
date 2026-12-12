import Foundation

/// Voice note speed, like WhatsApp: the pill in the player cycles 1x → 1.5x → 2x; the choice is kept.
/// Same as Android Utils/VoiceSpeed.java.
enum VoiceSpeed {
    private static let steps: [Float] = [1, 1.5, 2]
    static var current: Float {
        let v = UserDefaults.standard.float(forKey: "voice_speed")
        return steps.contains(v) ? v : 1
    }
    static func label(_ s: Float) -> String { s == 1.5 ? "1.5x" : "\(Int(s))x" }
    /// Next speed (saved).
    @discardableResult static func next() -> Float {
        let i = steps.firstIndex(of: current) ?? 0
        let n = steps[(i + 1) % steps.count]
        UserDefaults.standard.set(n, forKey: "voice_speed")
        return n
    }
}
