import CoreGraphics
import Foundation

// The layout invariants every composer, keyboard, spelling and terminal step must keep, as pure checks over frames
// and probe strings, so each can be shown to fail on a fabricated layout without the app
// (`ComposerLayoutCheckerGeometryTests`). The XCUITest layer that reads the live screen and reports is in
// `ComposerUITestSupport.swift` (`assertLayoutInvariants`).

// MARK: Surfaces and expectations

/// Which composer a step is about. Its identifiers are `<prefix>.bounds`, `.field`, `.send`, `.mic`, and for the
/// terminal `.attachments` (the +) and `.item.0` (the row's first item, the Shell History key by default).
enum ComposerSurface: String {
    case terminal
    case agent

    var prefix: String {
        switch self {
        case .terminal: "terminal.composer"
        case .agent: "agent.composer"
        }
    }

    /// The controls on the composer's bottom row that must always be there. The agent's composer has no + and
    /// no row items.
    var requiredControls: [String] {
        switch self {
        case .terminal: [prefix + ".send", prefix + ".mic", prefix + ".attachments"]
        case .agent: [prefix + ".send", prefix + ".mic"]
        }
    }

    /// The terminal row's first item. With no composer row set on the server or the device, the app fills the row
    /// with the Shell History key (`InputSurfaceResolver.items`), which shows once the focused pane's shell history
    /// has commands (`launchSimulatedTerminalForLayout` seeds some), so a default launch must show it there
    /// (`LayoutExpectations.requiresHistoryKey`). Checked for its place whenever it exists.
    var historyKey: String? {
        switch self {
        case .terminal: prefix + ".item.0"
        case .agent: nil
        }
    }

    /// The history key's accessibility label (`ShellHistoryMenuButton`).
    static let historyKeyLabel = "Shell History"
}

/// One invariant, named so a known bug can be expected to fail on exactly one of them.
enum LayoutInvariant: String, CaseIterable {
    /// The step left the composer and the keyboard as the step said (`composerOpen`, `keyboardUp`).
    case expectedState
    /// 1. The composer's bottom sits on the keyboard's top (the spelling row's when it shows), or with the keyboard
    /// down on what the app puts under it.
    case composerSitsOnKeyboard
    /// The checker's own keyboard reference: the keyboard element's frame is the screen's way up, and the app's
    /// keyboard edge (its inset) agrees with it. A disagreement means the other checks measured against a wrong
    /// edge, so no other invariant's expected failure covers it, only one a step names for it (`isNeverExpected`).
    case keyboardReferenceAgrees
    /// 2. The send, mic, + and hist row is fully on screen, above the keyboard, and hittable.
    case controlRowHittable
    /// 3. The composer never reaches under the keyboard, stays on screen, and stops growing at six lines.
    case composerAboveKeyboard
    /// 4. With the terminal at the bottom, the cursor's row ends above the composer (or the toolbar) and the
    /// agent's bar.
    case cursorVisible
    /// 5. The keyboard, the composer and the spelling row never send tmux a client size nor resize the pane.
    case noTmuxResize
    /// 6. The viewport moved no more than the step allows (`unheld=` on `terminal.pane.rows`).
    case noIntermediateViewport
    /// 7. The spelling row lies between the composer and the keys and is no wider than the screen.
    case spellingRowPlacement
    /// The focused pane is (or isn't) at its bottom row, as the step said.
    case terminalAtBottom
    /// No `redraw.place` and no `anchor.*` event: nothing put the viewport back after a scroll to the bottom.
    case noSnapBack

    /// An invariant that says whether the checks could be trusted at all, rather than anything about a bug: expected
    /// only by a step that names it in `LayoutExpectations.knownFailures` or `toleratedFailures`, for a bug in the
    /// app's own inset (`LayoutExpectations.names(_:)`).
    var isNeverExpected: Bool { self == .keyboardReferenceAgrees }
}

/// What a step allows. Each check runs unless the expectation for it is nil.
struct LayoutExpectations {
    /// Whether the surface's composer is on screen after the step. Checks 1-3 and 7 need it open.
    var composerOpen: Bool
    /// Whether the software keyboard is on screen after the step.
    var keyboardUp: Bool
    /// Whether the focused pane is at its bottom row. True also runs check 4; nil skips both.
    var terminalAtBottom: Bool?
    /// How many viewport moves the step may show (`unheld=` growth): 0, or 1 for a single intended app-driven
    /// move. Nil skips check 6; it must be nil across a user's scroll.
    var allowedViewportMoves: Int?
    /// Check 5: false only for a step that is meant to resize the pane (a rotation).
    var forbidsTmuxResize: Bool
    /// Runs the "no snap-back" check: after ↓ or a tap on scroll to bottom.
    var forbidsSnapBack: Bool
    /// Check 2 demands the Shell History key as the terminal row's first item. True for a default launch; a
    /// matrix that sets its own composer row (server `composers` or the device's composer items) passes false.
    var requiresHistoryKey: Bool
    /// Invariants a known bug fails in this state, with the reason. Each is wrapped in a strict `XCTExpectFailure`
    /// on its own, so every other check still fails normally and the test flags when the fix lands.
    var knownFailures: [LayoutInvariant: String]
    /// Invariants a known platform shortfall may fail in this state, with the reason: each wrapped in a non-strict
    /// `XCTExpectFailure`, so the step passes whether or not it fails (perf-31's gate #8, iOS 18 only).
    var toleratedFailures: [LayoutInvariant: String]

    /// Whether the step expects `invariant` to fail, surely or perhaps.
    func names(_ invariant: LayoutInvariant) -> Bool {
        knownFailures[invariant] != nil || toleratedFailures[invariant] != nil
    }

    init(
        composerOpen: Bool,
        keyboardUp: Bool,
        terminalAtBottom: Bool? = nil,
        allowedViewportMoves: Int? = 0,
        forbidsTmuxResize: Bool = true,
        forbidsSnapBack: Bool = false,
        requiresHistoryKey: Bool = true,
        knownFailures: [LayoutInvariant: String] = [:],
        toleratedFailures: [LayoutInvariant: String] = [:]
    ) {
        self.composerOpen = composerOpen
        self.keyboardUp = keyboardUp
        self.terminalAtBottom = terminalAtBottom
        self.allowedViewportMoves = allowedViewportMoves
        self.forbidsTmuxResize = forbidsTmuxResize
        self.forbidsSnapBack = forbidsSnapBack
        self.requiresHistoryKey = requiresHistoryKey
        self.knownFailures = knownFailures
        self.toleratedFailures = toleratedFailures
    }
}

/// What the probes said before a step: the newest log event's number and the pane's viewport move count.
struct LayoutMark: Equatable {
    /// The newest `terminal.log.events` number; the step's events are those after it.
    let eventNumber: Int
    /// `unheld=` on `terminal.pane.rows`, or nil when the probe wasn't there.
    let unheldViewportMoves: Int?
}

/// One failed invariant, with the numbers that failed it.
struct LayoutViolation: Equatable, CustomStringConvertible {
    let invariant: LayoutInvariant
    let detail: String

    var description: String { "\(invariant.rawValue): \(detail)" }

    /// The check couldn't run (a probe or a window of events was missing). Never absorbed by a known bug's
    /// expected failure, since it says nothing about the bug.
    var isUncheckable: Bool { detail.hasPrefix(LayoutViolation.uncheckablePrefix) }
    static let uncheckablePrefix = "can't check: "
}

// MARK: Probe readers

/// The `key=value;` pairs most probes print, by key; a pair without `=` is skipped.
func parseProbePairs(_ text: String) -> [String: String] {
    var fields: [String: String] = [:]
    for pair in text.split(separator: ";") {
        let parts = pair.split(separator: "=", maxSplits: 1)
        if parts.count == 2 { fields[String(parts[0])] = String(parts[1]) }
    }
    return fields
}

/// `terminal.pane.rows`: first line `<offset>/<maxRow>/<len> held=<0|1> sets=<N> unheld=<M>`, then the viewport's
/// top three rows (`GhosttyPaneScrollContainerView.testingRowsDescription`).
struct PaneRowsProbe: Equatable, CustomStringConvertible {
    let offset: Int
    let maxRow: Int
    let length: Int
    let isHeld: Bool
    /// Every viewport set the surface made.
    let sets: Int
    /// The sets made with no frame held over the pane: the moves that reached the screen.
    let unheld: Int
    let rows: [String]

    /// "At the bottom": the viewport's top row is the last it can be.
    var isAtBottom: Bool { offset == maxRow }

    var description: String {
        "\(offset)/\(maxRow)/\(length) held=\(isHeld ? 1 : 0) sets=\(sets) unheld=\(unheld) \(rows)"
    }

    /// Nil when `text` isn't the probe's form.
    init?(_ text: String) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let head = (lines.first ?? "").split(separator: " ").map(String.init)
        let state = (head.first ?? "").split(separator: "/").compactMap { Int($0) }
        func field(_ name: String) -> Int? {
            head.first { $0.hasPrefix(name + "=") }.flatMap { Int($0.dropFirst(name.count + 1)) }
        }
        guard state.count == 3, let held = field("held"), let sets = field("sets"), let unheld = field("unheld")
        else { return nil }
        offset = state[0]
        maxRow = state[1]
        length = state[2]
        isHeld = held == 1
        self.sets = sets
        self.unheld = unheld
        rows = Array(lines.dropFirst())
    }
}

/// `terminal.pane.document`: `key=value;` pairs, in points (`testingDocumentDescription`): `contentHeight`,
/// `offsetY`, `surfaceX`, `surfaceY`, `surfaceWidth`, `surfaceHeight`, `width`, `height`, `slide`, `cover`,
/// `cursorBottom` (-1 with no cursor in the frame), `contentBottom`, `cellHeight`, `screenY`.
struct PaneDocumentProbe: Equatable, CustomStringConvertible {
    let values: [String: Double]
    let text: String

    var description: String { text }

    /// Nil when `text` has none of the probe's keys the cursor needs.
    init?(_ text: String) {
        let values = parseProbePairs(text).compactMapValues(Double.init)
        guard ["offsetY", "surfaceY", "cursorBottom", "screenY"].allSatisfy({ values[$0] != nil }) else { return nil }
        self.values = values
        self.text = text
    }

    subscript(_ key: String) -> Double? { values[key] }

    /// The cursor row's bottom on the screen: the pane's top, the surface's place in the scroll view, the row in
    /// the surface. Nil when the frame shows no cursor.
    var cursorBottomOnScreen: Double? { onScreen("cursorBottom") }

    /// The bottom of the frame's lowest drawn row on the screen, nil when nothing is drawn.
    var contentBottomOnScreen: Double? { onScreen("contentBottom") }

    private func onScreen(_ key: String) -> Double? {
        guard let row = values[key], row >= 0 else { return nil }
        return (values["screenY"] ?? 0) + (values["surfaceY"] ?? 0) - (values["offsetY"] ?? 0) + row
    }
}

/// One line of `terminal.log.events`: `<n> <event> key=value...` (`VoiceMuxLogTestTap`, the last 150 kept).
struct LayoutLogEvent: Equatable {
    let number: Int
    let name: String
    let fields: [String: String]

    var line: String { ([String(number), name] + fields.sorted { $0.key < $1.key }.map { "\($0)=\($1)" }).joined(separator: " ") }

    /// Every well-formed line of the probe's value, oldest first.
    static func parse(_ text: String) -> [LayoutLogEvent] {
        text.split(separator: "\n").compactMap { line in
            let words = line.split(separator: " ").map(String.init)
            guard words.count >= 2, let number = Int(words[0]) else { return nil }
            var fields: [String: String] = [:]
            for word in words.dropFirst(2) {
                let pair = word.split(separator: "=", maxSplits: 1).map(String.init)
                if pair.count == 2 { fields[pair[0]] = pair[1] }
            }
            return LayoutLogEvent(number: number, name: words[1], fields: fields)
        }
    }
}

/// `terminal.keyboard.continuity`: `key=value;` pairs; `safeAreaBottom` is the terminal screen's bottom inset,
/// which is the keyboard's height (its accessory, the spelling row, included) while it is up, and the home
/// indicator's inset while it is down.
struct KeyboardContinuityProbe: Equatable {
    let owner: String
    let safeAreaBottom: Double
    let isTransitionActive: Bool
    let isAwaitingSystemKeyboard: Bool

    /// A keyboard transition the app is still running: frames read now may be the old layout's.
    var isTransitioning: Bool { isTransitionActive || isAwaitingSystemKeyboard }

    init?(_ text: String) {
        let fields = parseProbePairs(text)
        guard let owner = fields["owner"], let bottom = fields["safeAreaBottom"].flatMap(Double.init) else { return nil }
        self.owner = owner
        safeAreaBottom = bottom
        isTransitionActive = fields["transitionActive"] == "true"
        isAwaitingSystemKeyboard = fields["awaitingSystemKeyboard"] == "true"
    }
}

// MARK: Snapshot

/// A control on the composer's row as the screen had it.
struct ControlFrame: Equatable {
    let identifier: String
    let frame: CGRect
    let isHittable: Bool
    /// Its accessibility label, for a control that must be a particular item (the Shell History key).
    var label: String = ""
}

/// Everything the checks read after a step, once the frames settled.
struct LayoutSnapshot {
    /// The app's window, in its current orientation.
    var screen: CGRect
    /// `<prefix>.bounds`, nil when the composer isn't on screen.
    var composer: CGRect?
    /// `<prefix>.field`.
    var field: CGRect?
    /// The row's controls that exist.
    var controls: [ControlFrame]
    /// `app.keyboards.firstMatch` when on screen (`frame.height > 100 && frame.intersects(screen)`), read from the
    /// live element: an `app.snapshot()` gives the keyboard's frame unturned in landscape (iOS 26.3: (2, 75,
    /// 162x724) for the live (75, 238, 724x162)), and its keys' frames are empty there. Its top is
    /// `ComposerLayoutChecker.keyboardFrameOffset` below the keyboard's top as the app gets it; the spelling row
    /// is never part of it.
    var keyboard: CGRect?
    /// `terminal.keyboard.continuity`'s `safeAreaBottom`.
    var safeAreaBottom: Double?
    /// `<prefix>.spelling`, when the row shows.
    var spellingRow: CGRect?
    /// The keyboard toggle on the terminal's toolbar (`terminal.keyboard`), when the toolbar shows.
    var toolbar: CGRect?
    /// The agent's bar (`agent.dock`), which sits above the toolbar or the terminal composer.
    var agentDock: CGRect?
    /// The agent's drawer (`agent.drawer`).
    var agentDrawer: CGRect?
    var rows: PaneRowsProbe?
    var document: PaneDocumentProbe?
    /// The log events after the step's mark.
    var events: [LayoutLogEvent]?
    /// The oldest event the probe still kept, to tell a dropped window from an empty one.
    var oldestKeptEvent: Int?
    /// Whether the simulated server follows the client's size (`VOICEMUX_UI_TEST_TMUX_REDRAW` set): without it no
    /// step can send tmux a size worth seeing, and check 5 proves nothing.
    var serverFollowsClientSize: Bool
    /// The simulator's iOS major version, which sets `keyboardFrameOffset`.
    var systemMajorVersion: Int = 26
}

// MARK: Checks

enum ComposerLayoutChecker {
    /// The slack every frame comparison allows.
    static let tolerance: CGFloat = 1

    /// In landscape the text stops at six lines (116 pt at the default font); in portrait at the stops' share.
    static let maximumFieldHeight: CGFloat = 120

    /// The agent's drawer is a system sheet that floats over the keyboard and the home indicator by the system's
    /// inset: 9.5 pt over the keyboard and 16.3 pt over the home indicator on iOS 26.3.
    static let agentSheetInset: ClosedRange<CGFloat> = 0...24

    /// The edge the composer's bottom must sit on, and the gap allowed between them.
    struct KeyboardReference: Equatable {
        let name: String
        let top: CGFloat
        let gap: ClosedRange<CGFloat>
    }

    /// How far the top of `app.keyboards.firstMatch` lies below the keyboard's top as the app gets it (its
    /// frame-end, which sets the screen's bottom inset), measured with the probe's `safeAreaBottom` on an iPhone
    /// 17 Pro and 16 Pro: iOS 26.3 portrait 17 pt (keys' plane at 583, keyboard at 566), iOS 26.3 landscape 0
    /// (the toolbar's keyboard: 237 and 237), iOS 18.6 0 in either orientation (583 and 583). The spelling row is
    /// never inside that element: on both systems it sits on top of the keyboard's real top.
    static func keyboardFrameOffset(systemMajorVersion: Int, screen: CGRect) -> CGFloat {
        let isPortrait = screen.height > screen.width
        return systemMajorVersion >= 26 && isPortrait ? 17 : 0
    }

    /// The keyboard's real top, from the XCUITest keyboard element alone: nil with the keyboard down.
    static func keyboardTop(in snapshot: LayoutSnapshot) -> CGFloat? {
        snapshot.keyboard.map {
            $0.minY - keyboardFrameOffset(systemMajorVersion: snapshot.systemMajorVersion, screen: snapshot.screen)
        }
    }

    /// The top of what is under the composer, from `GhosttySurfaceScreen`'s layout: the composer takes the
    /// toolbar's place in the bottom chrome, which the screen puts in its bottom safe-area inset, under the
    /// chrome's bottom padding (`GhosttyPhoneChromeLayout.bottomPadding`: 2 pt compact, i.e. landscape or narrower
    /// than 420 pt, else 4 pt). So:
    /// - spelling row showing: its top (the row is the keyboard's accessory and sits on the keyboard);
    /// - keyboard up: the keyboard's real top, from the XCUITest keyboard frame less `keyboardFrameOffset`
    ///   (566 on an iPhone 17 Pro, iOS 26.3), not the app's own inset, which placed the composer;
    /// - keyboard down: nothing but that padding and the home indicator's safe area: its top,
    ///   `screen.maxY - safeAreaBottom` (840 there). Not the toolbar, which the open composer replaces.
    /// The terminal composer sits the chrome's bottom padding above it, give or take `tolerance`.
    /// The agent's composer is its drawer's bottom row, and the drawer floats `agentSheetInset` above the same edge.
    static func keyboardReference(_ surface: ComposerSurface, in snapshot: LayoutSnapshot) -> KeyboardReference? {
        let top: CGFloat
        let name: String
        if let row = snapshot.spellingRow {
            top = row.minY
            name = "the spelling row's top"
        } else if let keyboard = snapshot.keyboard, let keyboardTop = keyboardTop(in: snapshot) {
            top = keyboardTop
            name = "the keyboard's top (its element's \(points(keyboard.minY)) less \(points(keyboard.minY - keyboardTop)))"
        } else if let inset = snapshot.safeAreaBottom {
            top = snapshot.screen.maxY - CGFloat(inset)
            name = "the home indicator's safe area top (inset \(points(inset)))"
        } else {
            return nil
        }
        switch surface {
        case .terminal:
            let padding = chromeBottomPadding(screen: snapshot.screen)
            let reach = snapshot.keyboard == nil ? 0 : landscapeComposerReach(screen: snapshot.screen)
            return KeyboardReference(name: name, top: top, gap: (reach > 0 ? -reach : padding - tolerance)...(padding + tolerance))
        case .agent:
            return KeyboardReference(name: name, top: top, gap: agentSheetInset)
        }
    }

    /// SwiftUI's keyboard inset in landscape is 4 pt short of the keyboard element's frame while the composer has
    /// the keyboard (perf-31, iPhone 17 Pro, iOS 26.3: inset 160 for a keyboard at 238, so the app's edge is 242),
    /// and the composer stands on that edge, so its bottom margin reaches 2 pt over the keys' top edge while its
    /// controls stay clear. Checks 1 and 3 let the composer's bottom reach this far past the keyboard's top in
    /// landscape, and the reference check lets the inset fall this short; portrait is exact.
    static let landscapeKeyboardInsetShortfall: CGFloat = 4

    /// How far past the keyboard's top the composer's bottom may reach with the keyboard up: in landscape 3 pt
    /// (its 2 pt margin over the keys as measured, and a point of `tolerance`), in portrait 0.
    static func landscapeComposerReach(screen: CGRect) -> CGFloat {
        screen.width > screen.height ? 3 : 0
    }

    /// `GhosttyPhoneChromeLayout.bottomPadding`.
    static func chromeBottomPadding(screen: CGRect) -> CGFloat {
        let isCompact = screen.width > screen.height || screen.width < 420
        return isCompact ? 2 : 4
    }

    /// The highest edge of what covers the screen's foot: the spelling row, the keyboard as the app gets it, and
    /// the keyboard's real top, whichever is highest; with the keyboard down, the home indicator's safe area.
    static func coverTop(in snapshot: LayoutSnapshot) -> CGFloat {
        var tops: [CGFloat] = [snapshot.screen.maxY]
        if let inset = snapshot.safeAreaBottom { tops.append(snapshot.screen.maxY - CGFloat(inset)) }
        if let keyboardTop = keyboardTop(in: snapshot) { tops.append(keyboardTop) }
        if let row = snapshot.spellingRow { tops.append(row.minY) }
        return tops.min() ?? snapshot.screen.maxY
    }

    /// The slack between the app's keyboard edge and the keyboard element's: the probe prints whole points and the
    /// element's frame is in fractions of one.
    static let insetAgreement: CGFloat = 2

    /// The reference's own check: with the keyboard up, the app's keyboard edge (`screen.maxY - safeAreaBottom`,
    /// which placed the composer) is the keyboard's real top, less the spelling row when it shows. An inset that
    /// lags or misses the keyboard would carry the composer with it and pass the rest of check 1; a keyboard
    /// frame that is wrong would fail every other check for nothing. `shortfall` is how much lower the edge may
    /// be (`landscapeKeyboardInsetShortfall` in landscape).
    static func checkKeyboardInsetMatchesKeyboard(
        insetEdge: CGFloat, keyboardTop: CGFloat, spellingRow: CGRect?, shortfall: CGFloat = 0
    ) -> LayoutViolation? {
        let expected = keyboardTop - (spellingRow?.height ?? 0)
        guard insetEdge - expected > insetAgreement + shortfall || expected - insetEdge > insetAgreement else { return nil }
        let row = spellingRow.map { " less the spelling row's \(points($0.height))" } ?? ""
        return LayoutViolation(
            invariant: .keyboardReferenceAgrees,
            detail: "the app's keyboard edge \(points(insetEdge)) (its inset) isn't the keyboard's top "
                + "\(points(keyboardTop))\(row) = \(points(expected)): \(points(insetEdge - expected)) pt off"
        )
    }

    /// The keyboard element's frame lies on the screen and is wider than tall, as a keyboard is in either
    /// orientation: a frame read unturned in landscape (an `app.snapshot()` gives (2, 75, 162x724)) fails here
    /// instead of failing every other check against a top of 75.
    static func checkKeyboardFrameIsUpright(keyboard: CGRect, screen: CGRect) -> LayoutViolation? {
        let inside = keyboard.minX >= screen.minX - tolerance && keyboard.maxX <= screen.maxX + tolerance
            && keyboard.maxY <= screen.maxY + tolerance
        guard !inside || keyboard.width < keyboard.height else { return nil }
        return LayoutViolation(
            invariant: .keyboardReferenceAgrees,
            detail: "the keyboard element's frame \(describe(keyboard)) isn't a keyboard on the screen \(describe(screen))"
        )
    }

    /// 1. The composer's bottom is `reference.gap` above the reference's top.
    static func checkComposerSitsOnKeyboard(composer: CGRect, reference: KeyboardReference) -> LayoutViolation? {
        let gap = reference.top - composer.maxY
        guard !reference.gap.contains(gap) else { return nil }
        return LayoutViolation(
            invariant: .composerSitsOnKeyboard,
            detail: "the composer's bottom \(points(composer.maxY)) is \(points(gap)) pt above \(reference.name) "
                + "\(points(reference.top)); expected \(points(reference.gap.lowerBound))...\(points(reference.gap.upperBound))"
        )
    }

    /// 2. Each required control exists (with its label, where `labels` names one), and each control there is
    /// hittable, inside the screen across, inside the composer down, and ends above `coverTop`.
    static func checkControlRowHittable(
        controls: [ControlFrame], required: [String], labels: [String: String] = [:], composer: CGRect,
        screen: CGRect, coverTop: CGFloat
    ) -> [LayoutViolation] {
        var violations: [LayoutViolation] = []
        for identifier in required where !controls.contains(where: { $0.identifier == identifier }) {
            violations.append(LayoutViolation(invariant: .controlRowHittable, detail: "\(identifier) is missing"))
        }
        for (identifier, label) in labels.sorted(by: { $0.key < $1.key }) {
            if let control = controls.first(where: { $0.identifier == identifier }), control.label != label {
                violations.append(LayoutViolation(
                    invariant: .controlRowHittable,
                    detail: "\(identifier) is \"\(control.label)\", not \"\(label)\""
                ))
            }
        }
        for control in controls {
            let frame = control.frame
            var problems: [String] = []
            if !control.isHittable { problems.append("not hittable") }
            if frame.isEmpty { problems.append("empty") }
            if frame.minX < screen.minX - tolerance || frame.maxX > screen.maxX + tolerance {
                problems.append("off the screen's sides \(points(screen.minX))...\(points(screen.maxX))")
            }
            if frame.maxY > coverTop + tolerance {
                problems.append("its bottom \(points(frame.maxY)) is under the keyboard's top \(points(coverTop))")
            }
            if frame.minY < composer.minY - tolerance || frame.maxY > composer.maxY + tolerance {
                problems.append("outside the composer \(points(composer.minY))...\(points(composer.maxY))")
            }
            if !problems.isEmpty {
                violations.append(LayoutViolation(
                    invariant: .controlRowHittable,
                    detail: "\(control.identifier) \(describe(frame)): " + problems.joined(separator: ", ")
                ))
            }
        }
        return violations
    }

    /// 3. The composer ends above `coverTop` (or `reach` past it: `landscapeComposerReach`), starts on screen, and
    /// in landscape its field is no taller than six lines; in portrait it starts no higher than a quarter down.
    static func checkComposerAboveKeyboard(
        composer: CGRect, field: CGRect?, screen: CGRect, coverTop: CGFloat, reach: CGFloat = 0
    ) -> [LayoutViolation] {
        var violations: [LayoutViolation] = []
        if composer.maxY > coverTop + max(tolerance, reach) {
            violations.append(LayoutViolation(
                invariant: .composerAboveKeyboard,
                detail: "the composer \(describe(composer)) reaches \(points(composer.maxY - coverTop)) pt under "
                    + "the keyboard's top \(points(coverTop))"
            ))
        }
        if composer.minY < screen.minY - tolerance {
            violations.append(LayoutViolation(
                invariant: .composerAboveKeyboard,
                detail: "the composer \(describe(composer)) starts above the screen"
            ))
        }
        if let field, isPastFieldCap(field, composer: composer, screen: screen) {
            violations.append(LayoutViolation(
                invariant: .composerAboveKeyboard,
                detail: "the field is \(points(field.height)) pt, past its cap; composer at \(points(composer.minY))"
            ))
        }
        return violations
    }

    /// 4. The cursor's row ends at or above `coverTop` (the composer's top, or the toolbar's with it closed, and
    /// the agent's bar's). A program that hides the terminal's cursor and draws its own has none in its frames, so
    /// its lowest drawn row stands in for it.
    static func checkCursorVisible(document: PaneDocumentProbe, coverTop: CGFloat) -> LayoutViolation? {
        let cursor = document.cursorBottomOnScreen
        guard let bottom = cursor ?? document.contentBottomOnScreen else {
            return LayoutViolation(
                invariant: .cursorVisible, detail: "the pane's frame shows no cursor and nothing drawn: \(document)"
            )
        }
        guard CGFloat(bottom) > coverTop + tolerance else { return nil }
        let row = cursor == nil ? "the lowest drawn row (no cursor shown)" : "the cursor's row"
        return LayoutViolation(
            invariant: .cursorVisible,
            detail: "\(row) ends at \(points(bottom)), \(points(CGFloat(bottom) - coverTop)) pt under "
                + "the cover's top \(points(coverTop)): \(document)"
        )
    }

    /// The events that mean a step changed the size tmux is told: `clientSize.sent`, `pane.resized`, and
    /// `clientSize.policy` (scroll-02's Phase 6.1: logged only when the computed screen-size policy changes, so
    /// one on a keyboard, composer or spelling step means the measurement leaks the cover; until that lands the
    /// event never shows and the check passes on the other two).
    static let resizeEvents: Set<String> = ["clientSize.sent", "pane.resized", "clientSize.policy"]

    /// 5. None of `resizeEvents` among `events`.
    static func checkNoTmuxResize(events: [LayoutLogEvent]) -> LayoutViolation? {
        let resizes = events.filter { resizeEvents.contains($0.name) }
        guard !resizes.isEmpty else { return nil }
        return LayoutViolation(
            invariant: .noTmuxResize,
            detail: "\(resizes.count) resize event(s): " + resizes.map(\.line).joined(separator: " | ")
        )
    }

    /// 6. `unheld=` grew by no more than `allowed`.
    static func checkNoIntermediateViewport(before: Int, after: Int, allowed: Int) -> LayoutViolation? {
        let moves = after - before
        if moves < 0 {
            return LayoutViolation(
                invariant: .noIntermediateViewport,
                detail: "unheld went from \(before) to \(after): a different pane's count, so the step can't be judged"
            )
        }
        guard moves > allowed else { return nil }
        return LayoutViolation(
            invariant: .noIntermediateViewport,
            detail: "the viewport moved \(moves) times on screen (unheld \(before) -> \(after)); \(allowed) allowed"
        )
    }

    /// 7. The spelling row starts at or below the composer's bottom, ends at or above the keyboard's real top
    /// (`keyboardTop(in:)`; the row is never inside the keyboard element, on iOS 18.6 or 26.3), and fits the
    /// screen across.
    static func checkSpellingRowPlacement(
        row: CGRect, composer: CGRect?, keyboardTop: CGFloat?, screen: CGRect
    ) -> [LayoutViolation] {
        var problems: [String] = []
        if let composer, row.minY < composer.maxY - tolerance {
            problems.append("its top \(points(row.minY)) is \(points(composer.maxY - row.minY)) pt over the composer's bottom \(points(composer.maxY))")
        }
        if let keyboardTop, row.maxY > keyboardTop + tolerance {
            problems.append("its bottom \(points(row.maxY)) is under the keyboard's top \(points(keyboardTop))")
        }
        if row.width > screen.width + tolerance || row.minX < screen.minX - tolerance || row.maxX > screen.maxX + tolerance {
            problems.append("it is wider than the screen \(points(screen.width))")
        }
        guard !problems.isEmpty else { return [] }
        return [LayoutViolation(
            invariant: .spellingRowPlacement, detail: "the row \(describe(row)): " + problems.joined(separator: ", ")
        )]
    }

    /// The pane is at its bottom row, or isn't, as `expected`.
    static func checkTerminalAtBottom(rows: PaneRowsProbe, expected: Bool) -> LayoutViolation? {
        guard rows.isAtBottom != expected else { return nil }
        return LayoutViolation(
            invariant: .terminalAtBottom,
            detail: expected ? "the pane isn't at its bottom: \(rows)" : "the pane is at its bottom: \(rows)"
        )
    }

    /// No `redraw.place` and no `anchor.*` among `events`.
    static func checkNoSnapBack(events: [LayoutLogEvent]) -> LayoutViolation? {
        let moves = events.filter { $0.name == "redraw.place" || $0.name.hasPrefix("anchor.") }
        guard !moves.isEmpty else { return nil }
        return LayoutViolation(
            invariant: .noSnapBack,
            detail: "the viewport was put back: " + moves.map(\.line).joined(separator: " | ")
        )
    }

    /// Every check the expectations ask for, run on `snapshot`. A check whose input is missing (a probe that
    /// wasn't there) fails rather than passing on nothing.
    static func violations(
        in snapshot: LayoutSnapshot, surface: ComposerSurface, since mark: LayoutMark, expect: LayoutExpectations
    ) -> [LayoutViolation] {
        var violations: [LayoutViolation] = []
        func missing(_ invariant: LayoutInvariant, _ what: String) {
            violations.append(LayoutViolation(invariant: invariant, detail: LayoutViolation.uncheckablePrefix + what))
        }

        if (snapshot.composer != nil) != expect.composerOpen {
            violations.append(LayoutViolation(
                invariant: .expectedState,
                detail: expect.composerOpen ? "\(surface.prefix) isn't on screen" : "\(surface.prefix) is on screen"
            ))
        }
        if (snapshot.keyboard != nil) != expect.keyboardUp {
            violations.append(LayoutViolation(
                invariant: .expectedState,
                detail: expect.keyboardUp ? "the keyboard isn't up" : "the keyboard is up \(describe(snapshot.keyboard ?? .zero))"
            ))
        }

        let cover = coverTop(in: snapshot)
        let isLandscape = snapshot.screen.width > snapshot.screen.height
        let reach = snapshot.keyboard == nil ? 0 : landscapeComposerReach(screen: snapshot.screen)
        if let keyboard = snapshot.keyboard, let violation = checkKeyboardFrameIsUpright(keyboard: keyboard, screen: snapshot.screen) {
            violations.append(violation)
        }
        // The app's keyboard edge is the terminal screen's inset; the agent's drawer is a system sheet that the
        // keyboard lifts by itself, and the terminal's probes are hidden behind it while it holds the keyboard.
        if surface == .terminal, let keyboardTop = keyboardTop(in: snapshot) {
            if let inset = snapshot.safeAreaBottom {
                if let violation = checkKeyboardInsetMatchesKeyboard(
                    insetEdge: snapshot.screen.maxY - CGFloat(inset), keyboardTop: keyboardTop,
                    spellingRow: snapshot.spellingRow, shortfall: isLandscape ? landscapeKeyboardInsetShortfall : 0
                ) {
                    violations.append(violation)
                }
            } else {
                missing(.keyboardReferenceAgrees, "no terminal.keyboard.continuity probe for the app's keyboard edge")
            }
        }
        if let composer = snapshot.composer {
            if let reference = keyboardReference(surface, in: snapshot) {
                if let violation = checkComposerSitsOnKeyboard(composer: composer, reference: reference) {
                    violations.append(violation)
                }
            } else {
                missing(.composerSitsOnKeyboard, "no terminal.keyboard.continuity probe for the home indicator's inset")
            }
            let historyKey = expect.requiresHistoryKey ? surface.historyKey : nil
            violations += checkControlRowHittable(
                controls: snapshot.controls, required: surface.requiredControls + [historyKey].compactMap { $0 },
                labels: historyKey.map { [$0: ComposerSurface.historyKeyLabel] } ?? [:], composer: composer,
                screen: snapshot.screen, coverTop: cover
            )
            violations += checkComposerAboveKeyboard(
                composer: composer, field: snapshot.field, screen: snapshot.screen, coverTop: cover, reach: reach
            )
        }
        if let row = snapshot.spellingRow {
            violations += checkSpellingRowPlacement(
                row: row, composer: snapshot.composer, keyboardTop: keyboardTop(in: snapshot), screen: snapshot.screen
            )
        }

        if let atBottom = expect.terminalAtBottom {
            if let rows = snapshot.rows {
                if let violation = checkTerminalAtBottom(rows: rows, expected: atBottom) { violations.append(violation) }
            } else {
                missing(.terminalAtBottom, "no terminal.pane.rows probe")
            }
            if atBottom {
                // What covers the terminal's foot: the terminal composer when open, else the toolbar; and the
                // agent's bar above either.
                let terminalComposer = surface == .terminal ? snapshot.composer : nil
                let tops = [terminalComposer?.minY ?? snapshot.toolbar?.minY, snapshot.agentDock?.minY].compactMap { $0 }
                if let document = snapshot.document, let top = tops.min() {
                    if let violation = checkCursorVisible(document: document, coverTop: min(top, cover)) {
                        violations.append(violation)
                    }
                } else {
                    missing(.cursorVisible, "no terminal.pane.document probe or nothing over the terminal's foot")
                }
            }
        }

        // The invariants that read the step's events: a missing or cut window is filed under each of them.
        let eventInvariants = [
            expect.forbidsTmuxResize ? LayoutInvariant.noTmuxResize : nil, expect.forbidsSnapBack ? .noSnapBack : nil,
        ].compactMap { $0 }
        if !eventInvariants.isEmpty {
            if let events = snapshot.events {
                // Numbers start at 1, so a mark of 0 (no event yet) still needs event 1 kept.
                if let oldest = snapshot.oldestKeptEvent, oldest > mark.eventNumber + 1 {
                    for invariant in eventInvariants {
                        missing(invariant, "the log events probe dropped events after \(mark.eventNumber): the oldest it keeps is \(oldest)")
                    }
                }
                if expect.forbidsTmuxResize {
                    if !snapshot.serverFollowsClientSize {
                        missing(.noTmuxResize, "the simulated server ignores the client's size (set VOICEMUX_UI_TEST_TMUX_REDRAW)")
                    } else if let violation = checkNoTmuxResize(events: events) {
                        violations.append(violation)
                    }
                }
                if expect.forbidsSnapBack, let violation = checkNoSnapBack(events: events) {
                    violations.append(violation)
                }
            } else {
                for invariant in eventInvariants { missing(invariant, "no terminal.log.events probe") }
            }
        }

        if let allowed = expect.allowedViewportMoves {
            if let before = mark.unheldViewportMoves, let after = snapshot.rows?.unheld {
                if let violation = checkNoIntermediateViewport(before: before, after: after, allowed: allowed) {
                    violations.append(violation)
                }
            } else {
                missing(.noIntermediateViewport, "no terminal.pane.rows probe before or after the step")
            }
        }
        return violations
    }

    static func points(_ value: CGFloat) -> String { String(format: "%.1f", Double(value)) }
    static func points(_ value: Double) -> String { String(format: "%.1f", value) }
    static func describe(_ rect: CGRect) -> String {
        "(\(points(rect.minX)), \(points(rect.minY)), \(points(rect.width))x\(points(rect.height)))"
    }
}
