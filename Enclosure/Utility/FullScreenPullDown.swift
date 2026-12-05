import SwiftUI

/// Full screen lists (call, video call, group, message limit, you): pulling the list down past its
/// top brings the header back, the same as Android. The lists used to react only to the back arrow
/// in full screen, because their drag gestures are switched off (or swallowed by the scroll view)
/// once the list scrolls.
///
/// It reads how far the content has been pulled below the top of its scroll view (the rubber-band
/// overscroll), so it works whatever gesture the scroll view itself is running.
///
/// Usage:
///     ScrollView { content.fullScreenPullDownProbe() }
///         .fullScreenPullDown(enabled: isFullScreen) { handleSwipeDown() }
private enum FullScreenPullSpace {
    static let name = "fullScreenPullDownSpace"
}

private struct FullScreenPullOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct FullScreenPullDown: ViewModifier {
    let enabled: Bool
    let action: () -> Void
    /// How far past the top (points) the list has to be pulled.
    private let threshold: CGFloat = 80
    @State private var fired = false
    /// When the list came to rest at its top (nil while it shows rows further down). A list that
    /// has not scrolled yet is at its top from the start; its offset may never change before the
    /// first pull (the You tab), so there would be no event to start the clock.
    @State private var restingSince: Date? = .distantPast
    /// This pull started from a list that was already resting at its top (nil: no pull yet).
    @State private var armed: Bool?
    @State private var cooldownUntil = Date.distantPast

    func body(content: Content) -> some View {
        bouncing(content)
            .coordinateSpace(name: FullScreenPullSpace.name)
            .onPreferenceChange(FullScreenPullOffsetKey.self) { pulled in
                // Same guards as Android, so reading the list slowly never switches by accident:
                // scrolling up to the top and carrying on in one drag only stops at the top; the
                // header comes back on a fresh pull from a list that has been resting at its top.
                let now = Date()
                if pulled < -2 {                          // showing rows further down
                    restingSince = nil
                    armed = nil
                    fired = false
                } else if pulled <= 8 {                   // at rest at the top
                    if restingSince == nil { restingSince = now }
                    armed = nil
                    fired = false
                } else if armed == nil {                  // a pull just started
                    armed = restingSince.map { now.timeIntervalSince($0) > 0.35 } ?? false
                }
                guard enabled, armed == true, !fired, pulled > threshold, now >= cooldownUntil else { return }
                fired = true
                cooldownUntil = now.addingTimeInterval(0.7)
                let haptic = UIImpactFeedbackGenerator(style: .light)
                haptic.impactOccurred()
                action()
            }
    }
}

/// A scroll view whose content is shorter than the screen (the You tab) did not move at all, so
/// there was no overscroll to see. Let it rubber-band like a full list.
@ViewBuilder
private func bouncing<V: View>(_ v: V) -> some View {
    if #available(iOS 16.4, *) {
        v.scrollBounceBehavior(.always, axes: .vertical)
    } else {
        v
    }
}

private struct FullScreenPullDownProbe: ViewModifier {
    func body(content: Content) -> some View {
        content.background(
            GeometryReader { g in
                Color.clear.preference(key: FullScreenPullOffsetKey.self,
                                       value: g.frame(in: .named(FullScreenPullSpace.name)).minY)
            }
        )
    }
}

extension View {
    /// On the ScrollView: run `action` once when its content is pulled down past the top.
    func fullScreenPullDown(enabled: Bool, action: @escaping () -> Void) -> some View {
        modifier(FullScreenPullDown(enabled: enabled, action: action))
    }

    /// On the ScrollView's content (its top-level stack).
    func fullScreenPullDownProbe() -> some View {
        modifier(FullScreenPullDownProbe())
    }
}
