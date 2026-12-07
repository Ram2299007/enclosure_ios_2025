import SwiftUI

/// WhatsApp style date pills between chat messages ("Today", "Yesterday", "05 December 2026"),
/// above the first message of every day. Same as Android's ChatDateHeaders (1:1 and group chat).
enum ChatDateHeader {
    private static let output: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "dd MMMM yyyy"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    /// iOS stores "2026-12-05", Android "05 December 2026": both are the same day.
    private static let inputs: [DateFormatter] = ["yyyy-MM-dd", "dd MMMM yyyy"].map {
        let f = DateFormatter()
        f.dateFormat = $0
        f.locale = Locale(identifier: "en_US_POSIX")
        f.isLenient = false
        return f
    }

    /// The calendar day of a message: from its timestamp when it has one, else its stored date.
    static func day(timestamp: TimeInterval, currentDate: String?) -> Date? {
        if timestamp > 0 {
            let seconds = timestamp > 100_000_000_000 ? timestamp / 1000 : timestamp   // ms or seconds
            return Calendar.current.startOfDay(for: Date(timeIntervalSince1970: seconds))
        }
        var d = (currentDate ?? "").trimmingCharacters(in: .whitespaces)
        // Later messages of a day are marked with a leading ":" (":05 December 2026", Android too).
        while d.hasPrefix(":") { d = String(d.dropFirst()).trimmingCharacters(in: .whitespaces) }
        guard !d.isEmpty, !d.contains(":") else { return nil }   // a time, not a date
        for f in inputs {
            if let parsed = f.date(from: d) { return Calendar.current.startOfDay(for: parsed) }
        }
        return nil
    }

    /// The pill for a message: its label and day, or nil when it is not the first of its day.
    static func pill(day: Date?, previousDay: Date?, isFirst: Bool) -> (label: String, day: Date)? {
        guard let day, let label = header(day: day, previousDay: previousDay, isFirst: isFirst) else { return nil }
        return (label, day)
    }

    /// "Today", "Yesterday" or "05 December 2026".
    static func label(for day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(day) { return "Today" }
        if cal.isDateInYesterday(day) { return "Yesterday" }
        return output.string(from: day)
    }

    /// Label for a message on `day`, given the previous message's day (nil at the top).
    static func header(day: Date?, previousDay: Date?, isFirst: Bool) -> String? {
        guard let day else { return nil }
        if !isFirst, let previousDay, previousDay == day { return nil }
        let cal = Calendar.current
        if cal.isDateInToday(day) { return "Today" }
        if cal.isDateInYesterday(day) { return "Yesterday" }
        return output.string(from: day)
    }
}

/// The pill itself (between messages and at the top: the same size, so they never look doubled).
struct ChatDatePill: View {
    let text: String
    @Environment(\.colorScheme) private var scheme

    static let slotHeight: CGFloat = 40   // pill 24 + 8 above and below (Android: same)

    var body: some View {
        Text(text)
            .font(.custom("Inter18pt-Medium", size: 11))
            .foregroundColor(Color("TextColor"))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: 24)
            .background(
                Capsule().fill(scheme == .dark ? Color(hex: "#1B1C1C") : Color.white)
            )
            .overlay(
                Capsule().stroke(scheme == .dark ? Color(hex: "#2A2B2B") : Color(hex: "#E4E6EF"), lineWidth: 1)
            )
            .frame(maxWidth: .infinity)
            // 13 above, 3 below: with the row spacing around it this leaves the same gap above and
            // below the pill as on Android (it looked stuck to the message above).
            .padding(.top, 13)
            .padding(.bottom, 3)
            .frame(height: ChatDatePill.slotHeight)
    }
}

/// Where the day pills between messages are, so one pill can stay pinned at the top of the list
/// (WhatsApp style) and be pushed up by the next day's pill, like Android's ChatDateHeaders.
///
/// Only the pills report their position (one per day), and only the small views that observe this
/// object redraw while scrolling, not the chat screen.
final class StickyDateTracker: ObservableObject {
    static let space = "chatDateScroll"

    private struct Entry { var label: String; var minY: CGFloat }
    private var entries: [Date: Entry] = [:]

    /// The pill pinned at the top (nil: the first day's own pill is still in its place).
    @Published private(set) var label: String?
    /// Pushed up (negative) by the next day's pill.
    @Published private(set) var offset: CGFloat = 0
    /// The day whose own pill is under the pinned one (hidden, so it never shows twice).
    @Published private(set) var pinnedDay: Date?
    /// The pinned pill shows while the list moves and fades out once it rests (like Android).
    @Published private(set) var visible = true

    private var hideWork: DispatchWorkItem?

    func update(day: Date, label: String, minY: CGFloat) {
        let moved = entries[day].map { abs($0.minY - minY) > 0.5 } ?? false
        entries[day] = Entry(label: label, minY: minY)
        recompute()
        if moved { showForAWhile() }
        else if hideWork == nil { scheduleHide() }
    }

    /// Show the pinned pill now and hide it 1.5 s after the list stops moving.
    private func showForAWhile() {
        if !visible { visible = true }
        scheduleHide()
    }

    private func scheduleHide() {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.hideWork = nil
            if self.visible { self.visible = false }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    /// Days of the message rows that are loaded now (keyed by message id). The earliest is the day
    /// at the top of the list, even when that day's own pill row was never loaded (a chat that opens
    /// at its unread messages starts in the middle of a day).
    private var rowDays: [String: Date] = [:]

    func rowAppeared(id: String, day: Date?) {
        guard let day else { return }
        if rowDays[id] != day { rowDays[id] = day; recompute() }
    }

    func rowDisappeared(id: String) {
        if rowDays.removeValue(forKey: id) != nil { recompute() }
    }

    func reset() {
        entries = [:]
        rowDays = [:]
        recompute()
    }

    private func recompute() {
        let slot = ChatDatePill.slotHeight
        // Pills that reached the top (or left it): the latest of those days is pinned. A day that
        // scrolled away keeps its last position, which is still above the top.
        var candidates: [Date: String] = [:]
        for (day, e) in entries where e.minY <= 0 { candidates[day] = e.label }
        // The day of the top rows, unless its own pill is still showing below the top.
        if let topDay = rowDays.values.min(), (entries[topDay]?.minY ?? -1) <= 0 {
            candidates[topDay] = entries[topDay]?.label ?? ChatDateHeader.label(for: topDay)
        }
        let pinned = candidates.max { $0.key < $1.key }
        var newOffset: CGFloat = 0
        if let pinned {
            let below = entries.filter { $0.key > pinned.key && $0.value.minY > 0 }
            if let next = below.min(by: { $0.key < $1.key }), next.value.minY < slot {
                newOffset = next.value.minY - slot
            }
        }
        let newLabel = pinned?.value
        let newDay = pinned?.key
        if newLabel != label { label = newLabel }
        if newDay != pinnedDay { pinnedDay = newDay }
        if abs(newOffset - offset) > 0.5 || (newOffset == 0 && offset != 0) { offset = newOffset }
    }
}

/// The pinned pill at the top of the list.
struct StickyDatePill: View {
    @ObservedObject var tracker: StickyDateTracker

    var body: some View {
        if let label = tracker.label {
            ChatDatePill(text: label)
                .offset(y: tracker.offset)
                // Pushed up by the next day's pill it slides out under the list's top edge,
                // never over the chat header (name).
                .frame(height: ChatDatePill.slotHeight, alignment: .top)
                .clipped()
                .opacity(tracker.visible ? 1 : 0)
                .animation(.easeOut(duration: tracker.visible ? 0.12 : 0.25), value: tracker.visible)
                .allowsHitTesting(false)
        }
    }
}

/// A pill between messages that reports where it is.
private struct InlineDatePill: View {
    let text: String
    let day: Date
    @ObservedObject var tracker: StickyDateTracker

    var body: some View {
        ChatDatePill(text: text)
            // Hidden only while the pinned copy shows over it (it fades out when the list rests).
            .opacity(tracker.pinnedDay == day && tracker.visible ? 0 : 1)
            .background(
                GeometryReader { g in
                    let y = g.frame(in: .named(StickyDateTracker.space)).minY
                    Color.clear
                        .onAppear { tracker.update(day: day, label: text, minY: y) }
                        .onChange(of: y) { tracker.update(day: day, label: text, minY: $0) }
                }
            )
    }
}

extension View {
    /// Put a date pill above this message row when `header` is not nil.
    @ViewBuilder
    func chatDateHeader(_ header: (label: String, day: Date)?, tracker: StickyDateTracker) -> some View {
        chatDateHeaderPill(header, tracker: tracker)
    }

    /// Tell the tracker which day this loaded row belongs to (for the date pinned at the top).
    func chatDayRow(id: String, day: Date?, tracker: StickyDateTracker) -> some View {
        self
            .onAppear { tracker.rowAppeared(id: id, day: day) }
            .onDisappear { tracker.rowDisappeared(id: id) }
    }

    @ViewBuilder
    private func chatDateHeaderPill(_ header: (label: String, day: Date)?, tracker: StickyDateTracker) -> some View {
        if let header {
            VStack(spacing: 0) {
                InlineDatePill(text: header.label, day: header.day, tracker: tracker)
                self
            }
        } else {
            self
        }
    }
}
