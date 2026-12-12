import Observation
import UIKit

/// Something that just failed and may work on another try: a glyph in its severity's colour, a line, and at most
/// one action. It goes by itself. A toast with no severity confirms something that worked, such as a copy.
struct VoiceMuxToastItem: Equatable, Identifiable {
    struct Action {
        let title: String
        let run: @MainActor () -> Void
    }

    let id: UUID
    let severity: ErrorSeverity?
    let message: String
    let action: Action?
    /// How many times this same failure was posted while it showed.
    var count = 1
    /// How many other failures arrived in the burst this one is the newest of.
    var more = 0

    /// What the toast says: the message, how many times, and how many others.
    var text: String {
        var text = message
        if count > 1 { text += " (\(count))" }
        if more > 0 { text += " and \(more) more" }
        return text
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.severity == rhs.severity && lhs.message == rhs.message
            && lhs.action?.title == rhs.action?.title && lhs.count == rhs.count && lhs.more == rhs.more
    }
}

/// One toast at a time. A new failure replaces the one showing; the same failure again counts on it; failures that
/// come within a second of a toast appearing are a burst, shown as the newest with the rest counted. VoiceOver hears
/// each toast once, when it appears.
@Observable @MainActor
final class VoiceMuxToastQueue {
    static let duration: Duration = .seconds(4)
    static let durationWithAction: Duration = .seconds(6)
    static let confirmationDuration: Duration = .seconds(2)
    static let burstWindow: Duration = .seconds(1)
    /// The app's queue: the terminal, the composer, Settings and the sheets post here, and the root shows it.
    static let shared = VoiceMuxToastQueue()

    private(set) var current: VoiceMuxToastItem?

    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let announce: @MainActor (String) -> Void
    @ObservationIgnored private var dismissTimer: Task<Void, Never>?
    @ObservationIgnored private var burstTimer: Task<Void, Never>?

    /// How many of the queue's timers are running, for tests that move a manual clock.
    var pendingTimers: Int { (dismissTimer == nil ? 0 : 1) + (burstTimer == nil ? 0 : 1) }

    init(
        clock: any Clock<Duration> = ContinuousClock(),
        announce: @escaping @MainActor (String) -> Void = {
            UIAccessibility.post(notification: .announcement, argument: $0)
        }
    ) {
        self.clock = clock
        self.announce = announce
    }

    /// Says something worked, briefly.
    func confirm(_ message: String) {
        show(nil, message, action: nil)
    }

    func post(_ severity: ErrorSeverity, _ message: String, action: VoiceMuxToastItem.Action? = nil) {
        show(severity, message, action: action)
    }

    private func show(_ severity: ErrorSeverity?, _ message: String, action: VoiceMuxToastItem.Action?) {
        if var shown = current, shown.message == message, shown.severity == severity {
            shown.count += 1
            current = shown
        } else if let shown = current, burstTimer != nil {
            current = VoiceMuxToastItem(
                id: shown.id, severity: severity, message: message, action: action, more: shown.more + 1
            )
        } else {
            current = VoiceMuxToastItem(id: UUID(), severity: severity, message: message, action: action)
            announce(message)
            startBurstWindow()
        }
        startDismissTimer()
    }

    /// Takes `message`'s toast away, if it is the one showing: what it said is out of date.
    func dismiss(ifShowing message: String) {
        if current?.message == message { dismiss() }
    }

    func dismiss() {
        dismissTimer?.cancel()
        burstTimer?.cancel()
        dismissTimer = nil
        burstTimer = nil
        current = nil
    }

    private func startDismissTimer() {
        dismissTimer?.cancel()
        let duration = if current?.severity == nil {
            Self.confirmationDuration
        } else {
            current?.action == nil ? Self.duration : Self.durationWithAction
        }
        let clock = clock
        dismissTimer = Task { [weak self] in
            guard (try? await clock.sleep(for: duration)) != nil, !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    private func startBurstWindow() {
        burstTimer?.cancel()
        let clock = clock
        burstTimer = Task { [weak self] in
            guard (try? await clock.sleep(for: Self.burstWindow)) != nil, !Task.isCancelled else { return }
            self?.burstTimer = nil
        }
    }
}
