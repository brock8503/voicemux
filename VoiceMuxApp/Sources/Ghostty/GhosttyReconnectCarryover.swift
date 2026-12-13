import Combine
import SwiftUI
import UIKit

/// The previous runtime's terminal, kept alive across a reconnect so its panes and scrollback stay on screen and
/// scroll while the new runtime connects. Its connection is already shut; `release()` frees its surfaces.
@MainActor
final class GhosttyKeptTerminal {
    let surfaceLookup: GhosttyManagedSurfaceLookup
    let viewport: GhosttyTerminalViewportPresentationProjection
    private var onRelease: (() -> Void)?
    private let onAppActiveChange: (Bool) -> Void
    private let readScrollPositions: () -> [AnyHashable: GhosttyKeptScrollAnchor]
    private let takeStill: (UIView) -> UIView?

    init(
        surfaceLookup: GhosttyManagedSurfaceLookup,
        viewport: GhosttyTerminalViewportPresentationProjection,
        onAppActiveChange: @escaping (Bool) -> Void = { _ in },
        scrollPositions: @escaping () -> [AnyHashable: GhosttyKeptScrollAnchor] = { [:] },
        takeStill: @escaping (UIView) -> UIView? = { $0.snapshotView(afterScreenUpdates: false) },
        onRelease: @escaping () -> Void
    ) {
        self.surfaceLookup = surfaceLookup
        self.viewport = viewport
        self.onAppActiveChange = onAppActiveChange
        self.readScrollPositions = scrollPositions
        self.takeStill = takeStill
        self.onRelease = onRelease
    }

    /// The app coming to the foreground or leaving it: the kept terminal draws only while the app is active,
    /// and its runtime, no longer the session's, hears of it only from here.
    func setAppActive(_ active: Bool) {
        guard !isReleased else { return }
        onAppActiveChange(active)
    }

    var isReleased: Bool { onRelease == nil }

    /// The view the kept terminal shows in, while it has one.
    weak var shownView: UIView?

    /// A picture of the kept terminal as it shows now, for a last screen that won't move again; nil when it isn't
    /// on screen.
    func still() -> UIView? {
        guard !isReleased, let view = shownView, view.window != nil, !view.bounds.isEmpty else { return nil }
        return takeStill(view)
    }

    /// Where the user has scrolled each pane now, by the pane's id in its server, so the new terminal can open
    /// at the same place. Empty once released.
    func scrollPositions() -> [AnyHashable: GhosttyKeptScrollAnchor] {
        isReleased ? [:] : readScrollPositions()
    }

    /// Frees the kept runtime. Only the first call does anything.
    func release() {
        let onRelease = onRelease
        self.onRelease = nil
        onRelease?()
    }
}

/// Where a pane's viewport sits, counted up from its newest row, since a reconnect's new terminal has the same
/// recent lines at its bottom but may hold less history above them.
enum GhosttyKeptScrollPosition: Equatable {
    case bottom
    case rowsAboveBottom(UInt64, cellOffset: Double)

    init(_ state: GhosttySurfaceScrollState) {
        let maxRow = state.maxRow
        if state.offset >= maxRow {
            self = .bottom
        } else {
            self = .rowsAboveBottom(maxRow - state.offset, cellOffset: state.cellOffset)
        }
    }

    /// Rows above the followed bottom, with the tall grid's region (`GhosttyPaneGridScroll`) below the history: a rest
    /// in the grid is the travel's rows above it, and a row of history adds the whole travel. With no travel, `init(_:)`.
    init(_ state: GhosttySurfaceScrollState, grid: GhosttyPaneGridScroll) {
        let maxRow = state.maxRow
        if state.offset >= maxRow {
            let rows = grid.rowsAboveFollowedBottom
            self = rows == 0 ? .bottom : .rowsAboveBottom(rows, cellOffset: 0)
        } else if let lift = grid.pinLiftRows {
            // The window's top sits the pin's lift below the viewport's.
            let rows = maxRow - state.offset + grid.travelRows
            self = rows > lift ? .rowsAboveBottom(rows - lift, cellOffset: 0) : .bottom
        } else {
            self = .rowsAboveBottom(maxRow - state.offset + grid.travelRows, cellOffset: state.cellOffset)
        }
    }
}

/// Where a kept pane was scrolled, with the text of the rows at the top of its viewport. Output the pane printed
/// while the connection was down moves its bottom, so the new terminal finds those rows by their text rather
/// than by their distance from the bottom, when it can.
struct GhosttyKeptScrollAnchor: Equatable {
    let position: GhosttyKeptScrollPosition
    /// The viewport's first rows, top first, trailing spaces trimmed; empty when they couldn't be read.
    let topRows: [String]
    /// How far the tall grid's surface traveled (`GhosttyPaneGridScroll.travelRows`), which `position` counts in: a
    /// new terminal starts with none, and takes this before putting the place back (`GhosttyPaneGridScroll.carry`).
    var travelRows: UInt64 = 0

    static let bottom = GhosttyKeptScrollAnchor(position: .bottom, topRows: [])

    /// How many of the viewport's top rows the anchor carries.
    static let rowCount = 3

    /// Rows that can be found again: enough text in them, since blank rows and short ones are everywhere.
    var isFindable: Bool {
        Self.normalized(topRows.joined()).count >= Self.minimumKeyLength
    }

    static let minimumKeyLength = 8

    /// `text` without spaces, tabs or line breaks: how rows are compared, so a wrap at another width doesn't
    /// stop them matching.
    static func normalized(_ text: String) -> String {
        String(text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.map(Character.init))
    }
}

/// What a session's terminal carries from one runtime to the next across a reconnect: the last screen it drew,
/// either the previous terminal itself, kept alive, or a picture of it.
/// The root keeps one per session, since a reconnect replaces the screen along with its runtime.
@MainActor
final class GhosttyReconnectCarryover: ObservableObject {
    /// The terminal area's placeholder in the window, which the last screen is taken from.
    fileprivate weak var anchor: UIView?
    /// The last screen, shown under the reconnecting status until the new runtime draws.
    @Published private(set) var frozenFrame: UIView?

    /// What was typed into the terminal while it reconnected, offered in the composer once it is back.
    @Published private(set) var heldInput = GhosttyHeldInputBuffer()

    /// The last whole location the session's terminal knew, which a reconnected one shows until it knows its own
    /// (`GhosttyCarriedLocation`). Kept in memory only.
    @Published private(set) var lastLocation: TerminalLocationTitle?

    /// The new terminal has drawn, but a pane's scrolled-to rows aren't back yet: the last screen stays over it
    /// until they are.
    @Published var isAwaitingAnchor = false

    /// The new terminal has drawn, but its window isn't at this client's width and drawn there yet
    /// (`TmuxScreenFit`): the last screen stays over it until it is, or the wait runs out.
    @Published var isAwaitingFit = false

    /// The wait for the fit ran out and the last screen gave way: a veil says the window is still being fitted.
    @Published var isFitVeiled = false

    /// Counts the waits for a fit, so a late end of an earlier one does nothing.
    var fitWait = 0

    /// How long the last screen takes to fade into the reconnected one, and the fit veil to come and go, in seconds.
    static let fadeDuration = 0.2

    /// The terminal knows its whole location: kept for the next reconnect.
    func keepLocation(_ location: TerminalLocationTitle) {
        if lastLocation != location { lastLocation = location }
    }

    /// A restart's new session starts wherever tmux puts it, so the last location is dropped.
    func forgetLocation() {
        lastLocation = nil
    }

    /// The last screen fades into the reconnected one as it gives way, and a kept terminal is released only once
    /// it has: set for a screen held for the fit (`TmuxScreenFit`). Any other gives way at once, as it always has.
    @Published private(set) var fadesOut = false

    func fadeOutOnThaw() {
        fadesOut = true
    }

    /// The previous terminal, live and scrollable, shown in place of `frozenFrame` until the new runtime
    /// draws.
    @Published private(set) var liveTerminal: GhosttyKeptTerminal?

    /// Whether a last screen is kept, as a picture or as the live terminal.
    var hasFrozenFrame: Bool { frozenFrame != nil || liveTerminal != nil }

    /// Where the session's terminal sits sideways when it is wider than the screen. It is the session's, not a
    /// screen's, so the screen a reconnect builds, and the kept terminal shown over it, show the window where the
    /// last screen had it.
    let horizontalPan = GhosttyTerminalHorizontalPan()

    func hold(_ bytes: Data) {
        heldInput.append(bytes)
    }

    /// Keyboard or pasted text typed while reconnecting. An armed modifier would make it a control key, so
    /// the caller drops it along with the modifier instead.
    func holdText(_ text: String) {
        hold(Data(text.utf8))
    }

    /// A key pressed while reconnecting, as the bytes it would send: Backspace edits the held text, Return is
    /// dropped, and other keys are escape sequences the held input drops.
    func holdKeyEvent(_ event: GhosttySurfaceKeyEvent) {
        guard event.action != .release else { return }
        if event.keyCode == .backspace {
            hold(Data([0x7F]))
        }
    }

    func takeHeldInput() -> String {
        guard !heldInput.isEmpty else {
            heldInput = GhosttyHeldInputBuffer()
            return ""
        }
        return heldInput.take()
    }

    /// Takes the terminal area as it is on screen now. Keeps the screen already taken if the terminal isn't
    /// on screen, as when a reconnect follows another before the first drew.
    @discardableResult
    func freeze() -> FreezeOutcome {
        guard let anchor else { return .noAnchor }
        guard let window = anchor.window else { return .notInWindow }
        guard anchor.bounds.width > 0, anchor.bounds.height > 0 else { return .zeroSize }
        let rect = anchor.convert(anchor.bounds, to: window)
        guard let snapshot = window.resizableSnapshotView(
            from: rect,
            afterScreenUpdates: false,
            withCapInsets: .zero
        ) else {
            return .noSnapshot
        }
        keep(snapshot)
        return .snapshot
    }

    /// What `freeze()` kept, or why it kept nothing, for the reconnect log.
    enum FreezeOutcome: String, Equatable {
        case snapshot
        case noAnchor = "nothing_no_anchor"
        case notInWindow = "nothing_not_in_window"
        case zeroSize = "nothing_zero_size"
        case noSnapshot = "nothing_no_snapshot"
    }

    /// Keeps `frame` as the last screen, as `freeze()` does with the one it takes.
    func keep(_ frame: UIView) {
        isFitVeiled = false
        fadesOut = false
        frozenFrame = frame
    }

    /// Keeps the previous terminal itself as the last screen. A terminal kept before is released, so there is
    /// never more than one.
    func keep(live terminal: GhosttyKeptTerminal) {
        let previous = liveTerminal
        if takesStillOnReturn { takesStillOnReturn = false }
        isFitVeiled = false
        fadesOut = false
        frozenFrame = nil
        liveTerminal = terminal
        if previous !== terminal { previous?.release() }
    }

    /// A failure waiting for the user settled while the app was away, where no still can be taken: the kept
    /// terminal stays, shown behind the card, until the app is back and it is on screen, and its still is taken then.
    @Published var takesStillOnReturn = false

    /// Counts the returns that try to take the owed still, so only the latest one's tries count.
    var stillTries = 0

    /// Swaps a kept live terminal for a still of it and releases it, for a last screen that stays behind a card
    /// waiting for the user: nothing in it moves, so nothing needs to draw it. False when there is no still to keep.
    func settleToStill() -> Bool {
        guard let terminal = liveTerminal else { return frozenFrame != nil }
        guard let still = terminal.still() else { return false }
        if takesStillOnReturn { takesStillOnReturn = false }
        liveTerminal = nil
        frozenFrame = still
        terminal.release()
        return true
    }

    /// Drops the last screen, releasing a kept terminal.
    func thaw() {
        if takesStillOnReturn { takesStillOnReturn = false }
        if isAwaitingAnchor { isAwaitingAnchor = false }
        if isAwaitingFit { isAwaitingFit = false }
        if frozenFrame != nil { frozenFrame = nil }
        guard let liveTerminal else { return }
        self.liveTerminal = nil
        guard fadesOut else {
            liveTerminal.release()
            return
        }
        // Released once its fade has taken it off screen, so it draws until then.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.fadeDuration + 0.05) {
            liveTerminal.release()
        }
    }
}

/// Over a reconnected window still being fitted to this client's width once the last screen gave way: the window
/// dimmed and blurred under a label that says so, which taps pass through.
struct GhosttyFittingVeil: View {
    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .overlay(Color.black.opacity(0.25))
            Text("Fitting to phone…")
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Capsule().fill(Color(white: 0.24, opacity: 0.95)))
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("terminal.reconnect.fitting")
    }
}

/// Marks the terminal area for `GhosttyReconnectCarryover.freeze()`.
struct GhosttyReconnectFrameAnchor: UIViewRepresentable {
    let carryover: GhosttyReconnectCarryover

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        carryover.anchor = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        carryover.anchor = view
    }
}

/// The last screen, at full strength under the reconnecting status, which says it isn't live.
struct GhosttyFrozenFrameView: UIViewRepresentable {
    let frame: UIView

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.isUserInteractionEnabled = false
        container.clipsToBounds = true
        install(frame, in: container)
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        guard frame.superview !== container else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        install(frame, in: container)
    }

    private func install(_ frame: UIView, in container: UIView) {
        frame.frame = CGRect(origin: .zero, size: frame.bounds.size)
        frame.autoresizingMask = []
        container.addSubview(frame)
    }
}

/// Text typed while reconnecting, drawn grey over the last screen with a dotted underline, so it reads as
/// held and not yet in the terminal.
struct GhosttyHeldInputText: View {
    let text: String
    let underline: Color

    var body: some View {
        Text(text)
            .font(.system(size: 13, design: .monospaced))
            .foregroundStyle(Color.gray)
            .lineLimit(1)
            .truncationMode(.head)
            .padding(.bottom, 2)
            .overlay(alignment: .bottom) {
                Line()
                    .stroke(underline, style: StrokeStyle(lineWidth: 1.5, dash: [2, 2]))
                    .frame(height: 1.5)
            }
            .padding(12)
            .allowsHitTesting(false)
            .accessibilityIdentifier("terminal.heldInput")
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            return path
        }
    }
}
