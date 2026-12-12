import XCTest

/// The scroll soak: the user reading the history (drags, flings, holds, pauses, back to the bottom, the keyboard up
/// and down) while a program redraws a lot over a slow link, with the app's per-frame oracle
/// (`terminal.scroll.oracle`, `VOICEMUX_UI_TEST_SCROLL_PROBE`) watching every frame for the picture moving under them:
/// a move in the history, a flicker or bounce, rows flashing blank, a jump to the bottom or up into the history, a
/// mislaid alternate screen.
///
/// Off unless `VOICEMUX_SOAK=1` reaches the test runner (`TEST_RUNNER_VOICEMUX_SOAK=1 xcodebuild ...`), so trains and
/// lanes don't run it by default. The five `test…` cases are the PR-sized subset, a fixed condition and seed each.
/// `testSoak` runs the condition and seed in `VOICEMUX_SOAK_CONDITION` and `VOICEMUX_SOAK_SEED` for
/// `VOICEMUX_SOAK_SECONDS`, for the long soak (`tools/scroll-soak`); with `VOICEMUX_SOAK_REST=1` it makes no touches
/// and rests at the bottom. Every failure names its seed and condition and attaches the oracle's report, with the
/// frames around each violation, and the log events.
final class ScrollSoakUITests: VoiceMuxUITestCase {
    /// What the server does: `<workload>[+<workload>...]/<link>/<tall|short>[/kb]`, for example
    /// `ink+sync/slow/tall/kb`; `kb` keeps the keyboard up all along instead of raising and lowering it now and then.
    struct Condition: CustomStringConvertible {
        var workloads: [String]
        var link: String
        var tall: Bool
        var keyboardUp = false

        init(_ text: String) {
            let parts = text.split(separator: "/").map(String.init)
            workloads = (parts.first ?? "ink").split(separator: "+").map(String.init)
            link = parts.count > 1 ? parts[1] : "slow"
            tall = parts.count > 2 ? parts[2] != "short" : true
            keyboardUp = parts.count > 3 && parts[3] == "kb"
        }

        var description: String {
            workloads.joined(separator: "+") + "/\(link)/" + (tall ? "tall" : "short") + (keyboardUp ? "/kb" : "")
        }

        /// The server's redraw list.
        var redraw: String {
            workloads.compactMap { Self.redraws[$0] }.filter { !$0.isEmpty }.joined(separator: ",")
        }

        static let redraws = [
            "ink": "ink_live=12,ink_fps=20,ink_stream=4",
            "sync": "sync",
            "pause": "pause_every=6",
            "appends": "appends=60,region_clear=2",
            "clear": "clear_3j_after=20,spinner_fps=12",
            "editor": "alt=editor,alt_fps=10,alt_toggle=5",
            "repaint": "alt=repaint,alt_fps=1,alt_toggle=6",
            "repaintfast": "alt=repaint,alt_fps=15,alt_toggle=5",
            "pager": "alt=pager,alt_fps=5,alt_toggle=5",
            "burst": "alt=burst,alt_fps=10,alt_toggle=3",
            // Claude Code's own output, recorded at 50x83 and sanitized (`VOICEMUX_UI_TEST_TMUX_REPLAY`).
            "replay": "",
        ]

        /// The recorded Claude Code session the `replay` workload plays: its sanitized fixture in this bundle.
        var replayPath: String? {
            guard workloads.contains("replay") else { return nil }
            return Bundle(for: ScrollSoakUITests.self).path(forResource: "claude-code-50x83", ofType: "jsonl")
        }

        /// The link: `lan` is none, `slow` 50 to 400 ms with bursts and stalls, `bad` worse.
        func network(seed: UInt64) -> String? {
            switch link {
            case "slow": "seed=\(seed),latency=50-400,coalesce=0.3,stall=0.03:1000-2000"
            case "bad": "seed=\(seed),latency=100-800,coalesce=0.5,stall=0.08:1000-2500"
            default: nil
            }
        }
    }

    private static var environment: [String: String] { ProcessInfo.processInfo.environment }

    override func setUpWithError() throws {
        try XCTSkipUnless(Self.environment["VOICEMUX_SOAK"] == "1", "the scroll soak runs only with VOICEMUX_SOAK=1")
        try super.setUpWithError()
    }

    // MARK: The PR subset

    /// The failures the soak has found that scroll hasn't fixed yet, by the oracle's kind, each with its bug. A PR test
    /// expects them (not strictly, as they come and go with timing) and fails on any other kind.
    static let rowsBeforeGeometry = "scroll: a streamed line moves the rows a frame before the geometry follows "
        + "(soak #3/#4)"
    static let knownRace = ["flicker": rowsBeforeGeometry, "bounce": rowsBeforeGeometry, "dragJitter": rowsBeforeGeometry]
    static let knownAlternate = [
        "altMislaid": "scroll: travel and slide applied on the alternate screen (soak #1)",
        "altExit": "scroll: leaving the alternate screen doesn't show the bottom (soak #2)",
        "jumpUp": "scroll: leaving the alternate screen goes back into the history (soak #2)",
    ]

    @MainActor
    func testClaudeLikeRedrawsUnderLatency() throws {
        try soak(Condition("ink/slow/tall"), seed: 1, seconds: 25, known: Self.knownRace)
    }

    @MainActor
    func testSynchronizedClaudeLikeRedrawsUnderLatencyOnTheShortScreen() throws {
        try soak(Condition("ink+sync/slow/short"), seed: 2, seconds: 25, known: Self.knownRace)
    }

    @MainActor
    func testPausedAndRecapturedRedrawsUnderLatency() throws {
        try soak(Condition("ink+pause/slow/tall"), seed: 3, seconds: 25, known: Self.knownRace)
    }

    @MainActor
    func testAlternateScreenProgramsComingAndGoingUnderLatency() throws {
        try soak(
            Condition("repaint/slow/tall"), seed: 4, seconds: 25,
            known: Self.knownRace.merging(Self.knownAlternate) { first, _ in first }
        )
    }

    @MainActor
    func testFastAppendsWithRegionClearsUnderLatency() throws {
        try soak(Condition("appends/slow/tall"), seed: 5, seconds: 25, known: Self.knownRace)
    }

    // MARK: The long soak

    @MainActor
    func testSoak() throws {
        let condition = Condition(Self.environment["VOICEMUX_SOAK_CONDITION"] ?? "ink/slow/tall")
        let seed = Self.environment["VOICEMUX_SOAK_SEED"].flatMap(UInt64.init) ?? 1
        let seconds = Self.environment["VOICEMUX_SOAK_SECONDS"].flatMap(Double.init) ?? 60
        let rest = Self.environment["VOICEMUX_SOAK_REST"] == "1"
        try soak(condition, seed: seed, seconds: seconds, rest: rest)
    }

    // MARK: Soak

    @MainActor
    private func soak(
        _ condition: Condition, seed: UInt64, seconds: TimeInterval, known: [String: String] = [:], rest: Bool = false
    ) throws {
        let name = "seed=\(seed) condition=\(condition)"
        app.launchEnvironment["VOICEMUX_UI_TEST_SCROLL_PROBE"] = "1"
        app.launchEnvironment["VOICEMUX_TALL_SCREEN"] = condition.tall ? "1" : "0"
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_WINDOWS"] = #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REDRAW"] = condition.redraw
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"] = "600"
        if condition.workloads.contains("replay") {
            let path = try XCTUnwrap(condition.replayPath, "the replay fixture isn't in the test bundle")
            app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_REPLAY"] = path
        }
        if let network = condition.network(seed: seed) {
            app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_NETWORK"] = network
        }
        launchSeededSimulatorTerminal()
        if app.keyboards.firstMatch.exists != condition.keyboardUp { toggleKeyboard() }
        XCTAssertTrue(terminal.waitForExistence(timeout: 10), "no terminal: \(name)")
        XCTAssertTrue(oracleProbe.waitForExistence(timeout: 10), "no scroll oracle probe: \(name)")
        // The scrollback arrives and the redraws start.
        RunLoop.current.run(until: Date().addingTimeInterval(4))

        var random = SoakRandom(seed: seed)
        var actions: [String] = []
        let end = Date().addingTimeInterval(seconds)
        // At rest, the pane follows the output at the bottom with no touch, for a like-for-like recording.
        if rest { RunLoop.current.run(until: end) } else {
            // Into the history first, as the user does to read it.
            actions.append(perform(.dragUp(0.45), &random))
        }
        while !rest, Date() < end {
            let action = Action.next(&random)
            if case .keyboard = action, condition.keyboardUp { continue }
            actions.append(perform(action, &random))
        }
        // Rest at the end, so a move after the last action is seen.
        RunLoop.current.run(until: Date().addingTimeInterval(2))

        let report = (oracleProbe.value as? String) ?? ""
        let events = (app.descendants(matching: .any)["terminal.log.events"].firstMatch.value as? String) ?? ""
        attach("oracle \(name)", report)
        attach("actions \(name)", actions.joined(separator: "\n"))
        attach("events \(name)", events)
        let summary = report.split(separator: "\n").first.map(String.init) ?? "no report"
        let failures = Self.failures(in: summary)
        let counts = Self.failingCounts(in: summary)
        let knownCount = counts.filter { known[$0.key] != nil }.map(\.value).reduce(0, +)
        // One line a runner can collect, passed or failed.
        print("SOAK-RESULT \(name) \(summary)")
        XCTAssertNotNil(failures, "the oracle's report couldn't be read (\(name)): \(summary)")
        let violations = report.split(separator: "\n").filter { $0.hasPrefix("! ") }
        let (unknown, sameLineJumps) = Self.unknownViolations(violations, known: known)
        XCTAssertEqual(
            (failures ?? 0) - knownCount - sameLineJumps, 0,
            "\(name): \(summary)\n" + unknown.prefix(12).joined(separator: "\n")
        )
        if knownCount > 0 {
            let bugs = Set(counts.compactMap { known[$0.key] }).sorted().joined(separator: "; ")
            XCTExpectFailure(bugs, options: Self.nonStrict) {
                XCTFail("\(name): \(knownCount) known: " + violations.prefix(6).joined(separator: "\n"))
            }
        }
    }

    private static var nonStrict: XCTExpectedFailure.Options {
        let options = XCTExpectedFailure.Options()
        options.isStrict = false
        return options
    }

    /// The failing kinds' counts in the report's first line (all but `gridDrift` and `settle`).
    static func failingCounts(in summary: String) -> [String: Int] {
        var counts: [String: Int] = [:]
        for token in summary.split(separator: " ") {
            let parts = token.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, let value = Int(parts[1]), value > 0,
                  !["frames", "failures", "gridDrift", "settle"].contains(String(parts[0]))
            else { continue }
            counts[String(parts[0])] = value
        }
        return counts
    }

    /// `failures=N` in the report's first line.
    static func failures(in summary: String) -> Int? {
        summary.split(separator: " ").first { $0.hasPrefix("failures=") }.flatMap { Int($0.dropFirst(9)) }
    }

    // MARK: Driver

    /// One thing the user does. Up and down are the picture's way: up reads further back in the history (a finger
    /// dragging down the screen).
    enum Action {
        case dragUp(Double), dragDown(Double), flingUp, flingDown, holdUp(Double), pause(Double)
        case toBottom, keyboard

        /// The next action, with the user mostly reading the history: small and large drags, flings, holds, reading
        /// pauses, now and then back to the bottom or the keyboard up or down.
        static func next(_ random: inout SoakRandom) -> Action {
            switch random.int(100) {
            case 0..<18: .dragUp(random.unit(0.1, 0.25))
            case 18..<28: .dragUp(random.unit(0.35, 0.6))
            case 28..<42: .dragDown(random.unit(0.1, 0.3))
            case 42..<50: .flingUp
            case 50..<55: .flingDown
            case 55..<63: .holdUp(random.unit(0.1, 0.3))
            case 63..<88: .pause(random.unit(0.5, 3))
            case 88..<93: .toBottom
            default: .keyboard
            }
        }
    }

    @MainActor
    private func perform(_ action: Action, _ random: inout SoakRandom) -> String {
        let x = random.unit(0.2, 0.6)
        func drag(_ from: Double, _ to: Double, velocity: XCUIGestureVelocity, hold: TimeInterval) {
            let a = terminal.coordinate(withNormalizedOffset: CGVector(dx: x, dy: from))
            let b = terminal.coordinate(withNormalizedOffset: CGVector(dx: x, dy: to))
            a.press(forDuration: 0.05, thenDragTo: b, withVelocity: velocity, thenHoldForDuration: hold)
        }
        let started = Date()
        let text: String
        switch action {
        case .dragUp(let span):
            drag(0.3, 0.3 + span, velocity: .slow, hold: 0.15)
            text = String(format: "dragUp %.2f", span)
        case .dragDown(let span):
            drag(0.7, 0.7 - span, velocity: .slow, hold: 0.15)
            text = String(format: "dragDown %.2f", span)
        case .flingUp:
            drag(0.25, 0.7, velocity: .fast, hold: 0)
            text = "flingUp"
        case .flingDown:
            drag(0.7, 0.25, velocity: .fast, hold: 0)
            text = "flingDown"
        case .holdUp(let span):
            drag(0.3, 0.3 + span, velocity: .slow, hold: random.unit(1, 2))
            text = String(format: "holdUp %.2f", span)
        case .pause(let seconds):
            RunLoop.current.run(until: Date().addingTimeInterval(seconds))
            text = String(format: "pause %.1f", seconds)
        case .toBottom:
            let button = app.descendants(matching: .any)["terminal.scrollToBottom"].firstMatch
            if button.exists, button.isHittable {
                button.tap()
                text = "toBottom button"
            } else {
                drag(0.7, 0.2, velocity: .fast, hold: 0)
                text = "toBottom fling"
            }
        case .keyboard:
            toggleKeyboard()
            text = "keyboard"
        }
        return String(format: "%6.1fs ", Date().timeIntervalSince(started)) + text
    }

    @MainActor
    private func toggleKeyboard() {
        let keyboard = app.buttons["terminal.keyboard"]
        guard keyboard.waitForExistence(timeout: 3) else { return }
        let wasUp = app.keyboards.firstMatch.exists
        keyboard.tap()
        if wasUp {
            _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 5)
        } else {
            _ = app.keyboards.firstMatch.waitForExistence(timeout: 5)
        }
    }

    private var terminal: XCUIElement { app.otherElements["terminal.screen"].firstMatch }
    private var oracleProbe: XCUIElement { app.descendants(matching: .any)["terminal.scroll.oracle"].firstMatch }

    private func attach(_ name: String, _ text: String) {
        let attachment = XCTAttachment(string: text)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

/// SplitMix64, as the app's simulated link uses, so a seed drives the same actions on every machine.
struct SoakRandom {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed &* 0x2545_F491_4F6C_DD1D
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func int(_ bound: Int) -> Int {
        Int(next() % UInt64(max(bound, 1)))
    }

    mutating func unit(_ low: Double, _ high: Double) -> Double {
        low + (high - low) * Double(next() >> 11) / Double(1 << 53)
    }
}

extension ScrollSoakUITests {
    /// A `jumpUp` or `jumpToBottom` whose top line stayed ("from bottom line 1090 to line 1090"): the place went into
    /// the history, or back, where it was, as a pin moves Ghostty's viewport under a rest in the grid. No move the
    /// user sees.
    nonisolated static func isSameLineJump(_ line: some StringProtocol) -> Bool {
        guard line.hasPrefix("! jumpUp ") || line.hasPrefix("! jumpToBottom ") else { return false }
        let lines = line.components(separatedBy: " line ").dropFirst().map { $0.prefix { $0.isNumber } }
        return lines.count == 2 && Set(lines).count == 1
    }

    /// The report's `violations` of no kind in `known`, but for the same-line jumps (`isSameLineJump`), which are
    /// counted apart.
    static func unknownViolations(
        _ violations: [Substring], known: [String: String]
    ) -> (unknown: [Substring], sameLineJumps: Int) {
        let unknown = violations.filter { known[String($0.dropFirst(2).prefix { $0 != " " })] == nil }
        return (unknown.filter { !isSameLineJump($0) }, unknown.filter { isSameLineJump($0) }.count)
    }
}
