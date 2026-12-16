import SwiftUI
import UIKit

/// Live tutorial shown once at the start (Android: LiveTutorial + Spotlight): the user does each step
/// on the real screen. 1) ⋮ → Themes → pick a colour, 2) ⋮ → Sleep Lock → set the lock,
/// 3) open and collapse the header with the arrow, last: tap the Ec logo to start a chat. The stage is kept, so it goes on after a restart;
/// Settings → App tutorial starts it again.
final class LiveTutorial: ObservableObject {
    static let shared = LiveTutorial()

    enum Stage: Int {
        case themeMenu = 0, themeRow, themeScreen, lockMenu, lockRow, lockScreen,
             headerOpen, headerClose, finished, done
    }

    struct Step {
        let target: String
        let step: String
        let title: String
        let text: String
        /// LOOK mode: the lit area can be used and the card has "Next"; otherwise the user taps the lit control.
        let look: Bool
    }

    private static let key = "live_tutorial_stage"
    /// Only a new account (it gave its name on this phone) or Settings → App tutorial shows it.
    private static let eligibleKey = "live_tutorial_eligible"

    @Published private(set) var stage: Stage
    /// Where the marked controls are on screen (global coordinates).
    @Published var frames: [String: CGRect] = [:]
    /// Dialogs on screen (session ended, menus' dialogs, ...): the tutorial waits until they are gone.
    @Published var pauses: Set<String> = []

    func pause(_ id: String, _ on: Bool) {
        if on { if !pauses.contains(id) { pauses.insert(id) } } else if pauses.contains(id) { pauses.remove(id) }
    }

    /// Something is in front of the screens: a SwiftUI dialog that paused it, or anything presented
    /// over the app (permission prompts, sheets, alerts).
    var blocked: Bool {
        if !pauses.isEmpty { return true }
        for scene in UIApplication.shared.connectedScenes {
            guard let ws = scene as? UIWindowScene else { continue }
            for w in ws.windows where w.isKeyWindow || w.windowLevel == .normal {
                if w.rootViewController?.presentedViewController != nil { return true }
            }
        }
        return false
    }

    private init() {
        stage = Stage(rawValue: UserDefaults.standard.integer(forKey: LiveTutorial.key)) ?? .themeMenu
    }

    @Published private(set) var eligible = UserDefaults.standard.bool(forKey: LiveTutorial.eligibleKey)

    var active: Bool { eligible && stage != .done }

    private func setEligible(_ on: Bool) {
        eligible = on
        UserDefaults.standard.set(on, forKey: LiveTutorial.eligibleKey)
    }

    func set(_ s: Stage) {
        guard s != stage else { return }
        stage = s
        UserDefaults.standard.set(s.rawValue, forKey: LiveTutorial.key)
    }

    /// Settings → "App tutorial".
    func restart() { setEligible(true); set(.themeMenu) }
    /// A new account gave its name ("What's your name?"): the tutorial starts once that dialog closes.
    func newAccount() { restart() }
    /// Logged in to an account that already has a name and age: no tutorial.
    func existingAccount() { setEligible(false); set(.done) }
    func skip() { set(.done) }

    // MARK: events from the real controls

    func menuOpened() {
        if stage == .themeMenu { set(.themeRow) } else if stage == .lockMenu { set(.lockRow) }
    }
    /// The menu went away without its row being tapped: that step starts again.
    func menuClosed() {
        if stage == .themeRow { set(.themeMenu) } else if stage == .lockRow { set(.lockMenu) }
    }
    func themesTapped() { if stage == .themeRow { set(.themeScreen) } }
    func sleepLockTapped() { if stage == .lockRow { set(.lockScreen) } }
    /// The theme / lock screen was left with back: that step starts again.
    func themeScreenLeft() { if stage == .themeScreen { set(.themeMenu) } }
    func lockScreenLeft() { if stage == .lockScreen { set(.lockMenu) } }
    /// Last card: the Ec logo was tapped (it opens the contacts to start a chat).
    func logoTapped() { if stage == .finished { set(.done) } }
    func arrowTapped() {
        if stage == .headerOpen { set(.headerClose) } else if stage == .headerClose { set(.finished) }
    }

    /// "Next" / "Got it" on a LOOK card.
    func next() {
        switch stage {
        case .themeScreen: set(.lockMenu)
        case .lockScreen: set(.headerOpen)
        case .finished: set(.done)
        default: break
        }
    }

    var current: Step? {
        guard eligible else { return nil }
        switch stage {
        case .themeMenu:
            return Step(target: "menu", step: "Step 1 of 3", title: "Change your theme",
                        text: "Tap ⋮ to open the menu.", look: false)
        case .themeRow:
            return Step(target: "themesRow", step: "Step 1 of 3", title: "Change your theme",
                        text: "Tap Themes to choose your colour.", look: false)
        case .themeScreen:
            return Step(target: "themeColors", step: "Step 1 of 3", title: "Pick a colour",
                        text: "Tap a colour and press ✓: the whole app takes it. Colours with a lock come with Premium.",
                        look: true)
        case .lockMenu:
            return Step(target: "menu", step: "Step 2 of 3", title: "Lock the app",
                        text: "Tap ⋮ to open the menu.", look: false)
        case .lockRow:
            return Step(target: "lockRow", step: "Step 2 of 3", title: "Lock the app",
                        text: "Tap Sleep Lock to set your lock.", look: false)
        case .lockScreen:
            return Step(target: "lockSettings", step: "Step 2 of 3", title: "Set your lock",
                        text: "Turn the dial to choose your lock angle, then press ✓ to set it (Premium).",
                        look: true)
        case .headerOpen:
            return Step(target: "arrow", step: "Step 3 of 3", title: "Open the header",
                        text: "Tap the arrow to open the header: calls, message limit and more.", look: false)
        case .headerClose:
            return Step(target: "arrow", step: "Step 3 of 3", title: "Collapse the header",
                        text: "Tap the arrow again to collapse the header and see your chats.", look: false)
        case .finished:
            return Step(target: "logo", step: "Done", title: "You're all set!",
                        text: "Click Ec to start chat.", look: false)
        case .done:
            return nil
        }
    }
}

extension View {
    /// The tutorial waits while this dialog is showing.
    func tutorialPause(_ id: String, _ showing: Bool) -> some View {
        onAppear { LiveTutorial.shared.pause(id, showing) }
            .onChange(of: showing) { v in LiveTutorial.shared.pause(id, v) }
            .onDisappear { LiveTutorial.shared.pause(id, false) }
    }

    /// Marks a control the live tutorial can light up.
    func tutorialTarget(_ id: String) -> some View {
        background(
            GeometryReader { g in
                Color.clear
                    .onAppear { LiveTutorial.shared.frames[id] = g.frame(in: .global) }
                    .onChange(of: g.frame(in: .global)) { f in LiveTutorial.shared.frames[id] = f }
                    .onDisappear { LiveTutorial.shared.frames[id] = nil }
            }
        )
    }
}

/// The dimmed screen with a hole on the lit control and the step card. Taps in the hole reach the
/// real control under it; taps elsewhere are held back.
struct LiveTutorialOverlay: View {
    @ObservedObject private var t = LiveTutorial.shared
    /// Shown a moment after the step / its control appears, so screens and menus have settled.
    @State private var shownKey: String?
    /// A dialog / prompt is in front: wait (checked often, UIKit presentations don't publish).
    @State private var blocked = false
    /// Height of the step card, measured once it is laid out (to keep it on the screen).
    @State private var cardHeight: CGFloat = 150
    private let tick = Timer.publish(every: 0.4, on: .main, in: .common).autoconnect()

    private var key: String? {
        guard !blocked, let s = t.current, t.frames[s.target] != nil else { return nil }
        return "\(t.stage.rawValue)-\(s.target)"
    }

    var body: some View {
        GeometryReader { geo in
            if let s = t.current, let k = key, k == shownKey, let f = t.frames[s.target] {
                let origin = geo.frame(in: .global).origin
                let hole = f.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: -8, dy: -8)
                content(s, hole: hole, size: geo.size)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(key != nil && key == shownKey)
        .onAppear { blocked = t.blocked }
        .onReceive(tick) { _ in
            guard t.active else { return }
            let b = t.blocked
            if b != blocked { blocked = b }
        }
        .onChange(of: t.pauses) { _ in blocked = t.blocked }
        .task(id: key) {
            shownKey = nil
            guard let k = key else { return }
            try? await Task.sleep(nanoseconds: 650_000_000)
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.2)) { shownKey = k } }
        }
    }

    private var theme: Color { Color(hex: Constant.themeColor) }

    @ViewBuilder
    private func content(_ s: LiveTutorial.Step, hole: CGRect, size: CGSize) -> some View {
        let dim = Path { p in
            p.addRect(CGRect(origin: .zero, size: size))
            p.addRoundedRect(in: hole, cornerSize: CGSize(width: 16, height: 16))
        }
        let y = cardY(hole: hole, size: size)
        ZStack(alignment: .topLeading) {
            dim.fill(Color.black.opacity(0.62), style: FillStyle(eoFill: true))
                .contentShape(dim, eoFill: true)
                .onTapGesture { }
            RoundedRectangle(cornerRadius: 16)
                .stroke(theme, lineWidth: 3)
                .frame(width: hole.width, height: hole.height)
                .offset(x: hole.minX, y: hole.minY)
                .allowsHitTesting(false)
            card(s)
                .background(GeometryReader { g in
                    Color.clear
                        .onAppear { cardHeight = g.size.height }
                        .onChange(of: g.size.height) { h in cardHeight = h }
                })
                .frame(width: size.width)
                .offset(y: y)
        }
        .transition(.opacity)
    }

    /// Top of the card: below or above the lit control where it fits, inside the safe area (status
    /// bar / Dynamic Island / home indicator kept free). A lit area too big for that (lock screen,
    /// small phones) gets the card on its roomier side, over its edge, never off the screen.
    private func cardY(hole: CGRect, size: CGSize) -> CGFloat {
        let insets = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
            .first?.safeAreaInsets ?? .zero
        let gap: CGFloat = 14, m: CGFloat = 8
        let minY = insets.top + m
        let maxY = max(minY, size.height - insets.bottom - m - cardHeight)
        let belowY = hole.maxY + gap, aboveY = hole.minY - gap - cardHeight
        let preferBelow = hole.midY < size.height / 2
        if preferBelow && belowY <= maxY { return belowY }
        if !preferBelow && aboveY >= minY { return aboveY }
        if belowY <= maxY { return belowY }
        if aboveY >= minY { return aboveY }
        return (size.height - hole.maxY) > hole.minY ? maxY : minY
    }

    private func card(_ s: LiveTutorial.Step) -> some View {
        let last = s.step == "Done"
        return VStack(alignment: .leading, spacing: 0) {
            Text(s.step)
                .font(.custom("Inter18pt-Regular", size: 13))
                .foregroundColor(Color(hex: "#8A94A6"))
            Text(s.title)
                .font(.custom("Inter18pt-SemiBold", size: 19))
                .foregroundColor(Color(hex: "#0B1220"))
                .padding(.top, 4)
            Text(s.text)
                .font(.custom("Inter18pt-Regular", size: 15))
                .foregroundColor(Color(hex: "#2A3342"))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
            HStack {
                if !last || !s.look {   // a last card that waits for a tap can still be skipped
                    Button("Skip tutorial") { withAnimation { t.skip() } }
                        .font(.custom("Inter18pt-Regular", size: 14))
                        .foregroundColor(Color(hex: "#8A94A6"))
                }
                Spacer()
                if s.look {
                    Button(last ? "Got it" : "Next") { withAnimation { t.next() } }
                        .font(.custom("Inter18pt-SemiBold", size: 15))
                        .foregroundColor(theme)
                }
            }
            .padding(.top, 14)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color.white)
            .shadow(color: .black.opacity(0.25), radius: 12, y: 4))
        .padding(.horizontal, 16)
    }
}
