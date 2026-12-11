import UIKit

/// The 360° Sleep Lock dial, with the feel of Android's CircularSeekBar (me.tankery): 0° at 12 o'clock going
/// clockwise, the thumb right under the finger, it stops at 0 and 360 instead of jumping across the top, and one light
/// tick per degree. Used by both dials (lockScreen.swift: set the code, lockScreen2.swift: open the app).
enum SleepDial {
    private static let ticker = UISelectionFeedbackGenerator()

    /// The finger's angle around the centre: 0 at the top, clockwise, 0..<360.
    static func angle(at p: CGPoint, center c: CGPoint) -> CGFloat {
        var a = atan2(p.y - c.y, p.x - c.x) * 180 / .pi + 90
        if a < 0 { a += 360 }
        if a >= 360 { a -= 360 }
        return a
    }

    /// The new value for a finger at `p`: follows the finger, but past the top it stays at 360 (or 0).
    static func next(from current: CGFloat, finger p: CGPoint, center c: CGPoint) -> CGFloat {
        let a = angle(at: p, center: c)
        if current > 270 && a < 90 { return 360 }   // went on clockwise past 12 o'clock
        if current < 90 && a > 270 { return 0 }     // went back counter-clockwise past 12 o'clock
        return a
    }

    static func prepare() { ticker.prepare() }

    /// One light tick (cheap; called for every degree while dragging).
    static func tick() {
        ticker.selectionChanged()
        ticker.prepare()
    }
}
