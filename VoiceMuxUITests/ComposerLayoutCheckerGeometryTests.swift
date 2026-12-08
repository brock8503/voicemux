import CoreGraphics
import XCTest

/// The layout checker's checks on fabricated frames and probe strings, with no app: each passes on the layout an
/// iPhone 17 Pro (iOS 26.3) simulator showed, and fails on a bad one, including the two bugs photographed on the
/// phone (A: the keyboard over a tall composer's send row; B: the spelling row over the composer's bottom row).
final class ComposerLayoutCheckerGeometryTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 402, height: 874)
    private let keyboard = CGRect(x: 0, y: 583, width: 402, height: 233)
    private let mark = LayoutMark(eventNumber: 10, unheldViewportMoves: 3)

    private func controls(rowTop: CGFloat) -> [ControlFrame] {
        [
            ControlFrame(identifier: "terminal.composer.send", frame: CGRect(x: 347, y: rowTop, width: 44, height: 44), isHittable: true),
            ControlFrame(identifier: "terminal.composer.mic", frame: CGRect(x: 301, y: rowTop, width: 44, height: 44), isHittable: true),
            ControlFrame(identifier: "terminal.composer.attachments", frame: CGRect(x: 11, y: rowTop, width: 44, height: 44), isHittable: true),
            ControlFrame(
                identifier: "terminal.composer.item.0", frame: CGRect(x: 57, y: rowTop - 1, width: 57, height: 46),
                isHittable: true, label: "Shell History"
            ),
        ]
    }

    private let rowsAtBottom = "68/68/33 held=0 sets=0 unheld=3\npane 0 line 69\npane 0 line 70\npane 0 line 71"
    private let documentKeyboardUp = "contentHeight=2084.7;offsetY=1554.7;surfaceX=0.0;surfaceY=1201.3;surfaceWidth=400.0;"
        + "surfaceHeight=883.3;width=400.0;height=883.3;slide=353.3;cover=338.0;cursorBottom=724.3;contentBottom=706.7;"
        + "cellHeight=17.7;screenY=-9.3"
    private let events = "9 redraw.settled cause=launch\n10 pane.slid since_cover_ms=4\n11 pane.slid since_cover_ms=3"

    /// The terminal composer open with the keyboard up and one line typed, as the simulator drew it.
    private func cleanKeyboardUp() -> LayoutSnapshot {
        LayoutSnapshot(
            screen: screen,
            composer: CGRect(x: 8, y: 454, width: 386, height: 110),
            field: CGRect(x: 19, y: 478, width: 364, height: 36),
            controls: controls(rowTop: 516),
            keyboard: keyboard,
            safeAreaBottom: 308,
            spellingRow: nil,
            toolbar: nil,
            agentDock: CGRect(x: 306, y: 397, width: 44, height: 46),
            agentDrawer: nil,
            rows: PaneRowsProbe(rowsAtBottom),
            document: PaneDocumentProbe(documentKeyboardUp),
            events: LayoutLogEvent.parse(events).filter { $0.number > 10 },
            oldestKeptEvent: 9,
            serverFollowsClientSize: true
        )
    }

    private let keyboardUp = LayoutExpectations(composerOpen: true, keyboardUp: true, terminalAtBottom: true)

    private func violations(_ snapshot: LayoutSnapshot, _ expect: LayoutExpectations? = nil) -> [LayoutViolation] {
        ComposerLayoutChecker.violations(in: snapshot, surface: .terminal, since: mark, expect: expect ?? keyboardUp)
    }

    private func invariants(_ violations: [LayoutViolation]) -> Set<LayoutInvariant> {
        Set(violations.map(\.invariant))
    }

    // MARK: Probe readers

    func testTheProbeReadersReadTheAppsFormats() throws {
        let rows = try XCTUnwrap(PaneRowsProbe("12/68/33 held=1 sets=4 unheld=2\na\nb\nc"))
        XCTAssertEqual([rows.offset, rows.maxRow, rows.length, rows.sets, rows.unheld], [12, 68, 33, 4, 2])
        XCTAssertTrue(rows.isHeld)
        XCTAssertFalse(rows.isAtBottom)
        XCTAssertEqual(rows.rows, ["a", "b", "c"])
        XCTAssertNil(PaneRowsProbe("12/68 held=0 sets=0 unheld=0"))
        XCTAssertNil(PaneRowsProbe("12/68/33 held=0"), "a first line without its counters is not the probe's")

        let document = try XCTUnwrap(PaneDocumentProbe(documentKeyboardUp))
        XCTAssertEqual(try XCTUnwrap(document.cursorBottomOnScreen), -9.3 + 1201.3 - 1554.7 + 724.3, accuracy: 0.01)
        XCTAssertNil(PaneDocumentProbe("contentHeight=1;offsetY=2").flatMap(\.cursorBottomOnScreen))
        XCTAssertNil(try XCTUnwrap(PaneDocumentProbe("offsetY=0;surfaceY=0;cursorBottom=-1.0;screenY=0")).cursorBottomOnScreen)

        let parsed = LayoutLogEvent.parse("7 clientSize.sent cols=80 rows=24\nnoise\n8 pane.slid")
        XCTAssertEqual(parsed.map(\.number), [7, 8])
        XCTAssertEqual(parsed.first?.fields["cols"], "80")

        let continuity = try XCTUnwrap(KeyboardContinuityProbe(
            "owner=composer;firstResponder=false;willHide=1;liveViewport=402.0x590.3;effectiveViewport=402.0x590.3;"
                + "bottomChrome=184.0;safeAreaBottom=308.0;transitionActive=false;awaitingSystemKeyboard=false"
        ))
        XCTAssertEqual(continuity.owner, "composer")
        XCTAssertEqual(continuity.safeAreaBottom, 308)
    }

    // MARK: Clean layouts pass

    func testACleanLayoutPassesEveryCheck() {
        XCTAssertEqual(violations(cleanKeyboardUp()), [])
    }

    func testACleanKeyboardDownComposerSitsTwoPointsAboveTheHomeIndicator() {
        var snapshot = cleanKeyboardUp()
        snapshot.keyboard = nil
        snapshot.safeAreaBottom = 34
        snapshot.composer = CGRect(x: 8, y: 728, width: 386, height: 110)
        snapshot.field = CGRect(x: 19, y: 752, width: 364, height: 36)
        snapshot.controls = controls(rowTop: 790)
        snapshot.agentDock = CGRect(x: 306, y: 671, width: 44, height: 46)
        snapshot.document = PaneDocumentProbe(documentKeyboardUp.replacingOccurrences(of: "offsetY=1554.7", with: "offsetY=1272.0"))
        XCTAssertEqual(violations(snapshot, LayoutExpectations(composerOpen: true, keyboardUp: false, terminalAtBottom: true)), [])
    }

    // MARK: Each check fails on a bad layout

    func testStateFailsWhenTheKeyboardOrComposerIsNotAsTheStepSaid() {
        let wrong = violations(cleanKeyboardUp(), LayoutExpectations(composerOpen: false, keyboardUp: false))
        XCTAssertEqual(wrong.filter { $0.invariant == .expectedState }.count, 2, "\(wrong)")
    }

    /// Bug B as the phone showed it and the simulator drew it: the spelling row up (the keyboard grew 46 pt) and
    /// the composer lifted only 36 pt, so its bottom row is under the row.
    func testBugBTheSpellingRowOverTheComposersBottomRowFails() {
        var snapshot = cleanKeyboardUp()
        snapshot.safeAreaBottom = 354
        snapshot.spellingRow = CGRect(x: 0, y: 520, width: 402, height: 46)
        snapshot.composer = CGRect(x: 8, y: 417.67, width: 386, height: 110)
        snapshot.field = CGRect(x: 19, y: 441.67, width: 364, height: 36)
        snapshot.controls = controls(rowTop: 479.67)
        let found = violations(snapshot)
        XCTAssertEqual(
            invariants(found), [.composerSitsOnKeyboard, .composerAboveKeyboard, .spellingRowPlacement, .controlRowHittable],
            "\(found)"
        )
        XCTAssertNotNil(ComposerLayoutChecker.checkSpellingRowPlacement(
            row: CGRect(x: 0, y: 520, width: 402, height: 46), composer: snapshot.composer, keyboardTop: 566, screen: screen
        ).first)
        // Lifted the whole 46 pt, it passes.
        snapshot.composer = CGRect(x: 8, y: 408, width: 386, height: 110)
        snapshot.field = CGRect(x: 19, y: 432, width: 364, height: 36)
        snapshot.controls = controls(rowTop: 470)
        XCTAssertEqual(violations(snapshot), [])
    }

    /// Bug A as the phone showed it and the simulator drew it: twelve lines typed, the composer grew to its six
    /// lines but downward, under the keyboard, with its send row behind the keys.
    func testBugATheKeyboardOverATallComposersSendRowFails() {
        var snapshot = cleanKeyboardUp()
        snapshot.composer = CGRect(x: 8, y: 417.67, width: 386, height: 190)
        snapshot.field = CGRect(x: 19, y: 441.67, width: 364, height: 116)
        snapshot.controls = controls(rowTop: 559.67)
        let found = violations(snapshot)
        XCTAssertEqual(invariants(found), [.composerSitsOnKeyboard, .composerAboveKeyboard, .controlRowHittable], "\(found)")
        XCTAssertTrue(
            found.contains { $0.invariant == .controlRowHittable && $0.detail.contains("terminal.composer.send") },
            "the send key under the keyboard isn't named: \(found)"
        )
        // Grown upward from its place on the keyboard, it passes.
        snapshot.composer = CGRect(x: 8, y: 374, width: 386, height: 190)
        snapshot.field = CGRect(x: 19, y: 398, width: 364, height: 116)
        snapshot.controls = controls(rowTop: 516)
        XCTAssertEqual(violations(snapshot), [])
    }

    func testComposerSitsOnKeyboardFailsWhenTheComposerFloatsAboveIt() {
        let reference = ComposerLayoutChecker.KeyboardReference(name: "the keyboard's top", top: 566, gap: 1...3)
        XCTAssertNil(ComposerLayoutChecker.checkComposerSitsOnKeyboard(composer: CGRect(x: 8, y: 454, width: 386, height: 110), reference: reference))
        let floating = ComposerLayoutChecker.checkComposerSitsOnKeyboard(
            composer: CGRect(x: 8, y: 440, width: 386, height: 110), reference: reference
        )
        XCTAssertEqual(floating?.invariant, .composerSitsOnKeyboard)
        XCTAssertTrue(floating?.detail.contains("16.0 pt above the keyboard's top 566.0") == true, "\(String(describing: floating))")
    }

    func testControlRowHittableFailsForAMissingOffScreenOrUnhittableControl() {
        let composer = CGRect(x: 8, y: 454, width: 386, height: 110)
        var row = controls(rowTop: 516)
        XCTAssertEqual(ComposerLayoutChecker.checkControlRowHittable(
            controls: row, required: ComposerSurface.terminal.requiredControls, composer: composer, screen: screen, coverTop: 566
        ), [])
        row.removeFirst()
        row[0] = ControlFrame(identifier: row[0].identifier, frame: row[0].frame, isHittable: false)
        row[1] = ControlFrame(identifier: row[1].identifier, frame: row[1].frame.offsetBy(dx: -40, dy: 0), isHittable: true)
        let found = ComposerLayoutChecker.checkControlRowHittable(
            controls: row, required: ComposerSurface.terminal.requiredControls, composer: composer, screen: screen, coverTop: 566
        )
        XCTAssertEqual(found.count, 3, "\(found)")
        XCTAssertTrue(found.allSatisfy { $0.invariant == .controlRowHittable })
        XCTAssertTrue(found[0].detail.contains("send is missing"))
    }

    func testComposerAboveKeyboardFailsForAFieldPastSixLinesOrAComposerOffTheTop() {
        let found = ComposerLayoutChecker.checkComposerAboveKeyboard(
            composer: CGRect(x: 8, y: -20, width: 386, height: 300), field: CGRect(x: 19, y: 4, width: 364, height: 220),
            screen: screen, coverTop: 566
        )
        XCTAssertEqual(found.count, 2, "\(found)")
    }

    func testCursorVisibleFailsWhenTheCursorRowEndsUnderTheComposer() throws {
        let document = try XCTUnwrap(PaneDocumentProbe(documentKeyboardUp))
        XCTAssertNil(ComposerLayoutChecker.checkCursorVisible(document: document, coverTop: 397))
        let hidden = ComposerLayoutChecker.checkCursorVisible(document: document, coverTop: 340)
        XCTAssertEqual(hidden?.invariant, .cursorVisible)
        // A program that hides the terminal's cursor: its lowest drawn row (344 on screen) stands in for it.
        let noCursor = try XCTUnwrap(PaneDocumentProbe(documentKeyboardUp.replacingOccurrences(of: "cursorBottom=724.3", with: "cursorBottom=-1.0")))
        XCTAssertNil(ComposerLayoutChecker.checkCursorVisible(document: noCursor, coverTop: 397))
        let covered = ComposerLayoutChecker.checkCursorVisible(document: noCursor, coverTop: 330)
        XCTAssertEqual(covered?.invariant, .cursorVisible)
        XCTAssertTrue(covered?.detail.contains("the lowest drawn row") == true, "\(String(describing: covered))")
        let empty = try XCTUnwrap(PaneDocumentProbe(noCursor.text.replacingOccurrences(of: "contentBottom=706.7", with: "contentBottom=-1.0")))
        XCTAssertNotNil(ComposerLayoutChecker.checkCursorVisible(document: empty, coverTop: 397))

        var snapshot = cleanKeyboardUp()
        snapshot.document = PaneDocumentProbe(documentKeyboardUp.replacingOccurrences(of: "offsetY=1554.7", with: "offsetY=1484.0"))
        XCTAssertEqual(invariants(violations(snapshot)), [.cursorVisible])
    }

    func testNoTmuxResizeFailsOnAClientSizeOrPaneResize() {
        XCTAssertNil(ComposerLayoutChecker.checkNoTmuxResize(events: LayoutLogEvent.parse(events)))
        var snapshot = cleanKeyboardUp()
        snapshot.events = LayoutLogEvent.parse("11 clientSize.sent cols=44 rows=20\n12 pane.resized pane=%0")
        let found = violations(snapshot)
        XCTAssertEqual(invariants(found), [.noTmuxResize])
        XCTAssertTrue(found[0].detail.contains("2 resize event(s)"), "\(found)")
    }

    /// scroll-02's `clientSize.policy` (Phase 6.1) is logged only when the screen-size policy changes: on a
    /// keyboard, composer or spelling step it means the measurement leaks the cover. A rotation may log it.
    func testNoTmuxResizeFailsOnAScreenSizePolicyChange() {
        var snapshot = cleanKeyboardUp()
        snapshot.events = LayoutLogEvent.parse("11 clientSize.policy cols=44 rows=20 cover=338")
        let found = violations(snapshot)
        XCTAssertEqual(invariants(found), [.noTmuxResize])
        XCTAssertTrue(found[0].detail.contains("clientSize.policy"), "\(found)")
        var rotation = keyboardUp
        rotation.forbidsTmuxResize = false
        XCTAssertEqual(violations(snapshot, rotation), [])
        // Until scroll-02 lands the event, a window without it passes.
        XCTAssertNil(ComposerLayoutChecker.checkNoTmuxResize(events: LayoutLogEvent.parse(events)))
    }

    func testNoTmuxResizeCannotPassWhenTheServerIgnoresTheClientSizeOrEventsWereDropped() {
        var snapshot = cleanKeyboardUp()
        snapshot.serverFollowsClientSize = false
        XCTAssertEqual(invariants(violations(snapshot)), [.noTmuxResize])
        snapshot = cleanKeyboardUp()
        snapshot.oldestKeptEvent = 40
        XCTAssertEqual(invariants(violations(snapshot)), [.noTmuxResize])
        snapshot = cleanKeyboardUp()
        snapshot.events = nil
        XCTAssertEqual(invariants(violations(snapshot)), [.noTmuxResize])
    }

    func testNoIntermediateViewportFailsPastTheAllowedMoves() {
        XCTAssertNil(ComposerLayoutChecker.checkNoIntermediateViewport(before: 3, after: 4, allowed: 1))
        XCTAssertEqual(ComposerLayoutChecker.checkNoIntermediateViewport(before: 3, after: 6, allowed: 1)?.invariant, .noIntermediateViewport)
        XCTAssertNotNil(ComposerLayoutChecker.checkNoIntermediateViewport(before: 3, after: 1, allowed: 1), "another pane's count")

        var snapshot = cleanKeyboardUp()
        snapshot.rows = PaneRowsProbe(rowsAtBottom.replacingOccurrences(of: "unheld=3", with: "unheld=4"))
        XCTAssertEqual(invariants(violations(snapshot)), [.noIntermediateViewport])
        var allowsOne = keyboardUp
        allowsOne.allowedViewportMoves = 1
        XCTAssertEqual(violations(snapshot, allowsOne), [])
    }

    func testSpellingRowPlacementFailsUnderTheKeysOrWiderThanTheScreen() {
        let composer = CGRect(x: 8, y: 408, width: 386, height: 110)
        XCTAssertEqual(ComposerLayoutChecker.checkSpellingRowPlacement(
            row: CGRect(x: 0, y: 520, width: 402, height: 46), composer: composer, keyboardTop: 566, screen: screen
        ), [])
        XCTAssertEqual(ComposerLayoutChecker.checkSpellingRowPlacement(
            row: CGRect(x: 0, y: 560, width: 402, height: 46), composer: composer, keyboardTop: 566, screen: screen
        ).first?.invariant, .spellingRowPlacement)
        XCTAssertEqual(ComposerLayoutChecker.checkSpellingRowPlacement(
            row: CGRect(x: 0, y: 520, width: 520, height: 46), composer: composer, keyboardTop: 566, screen: screen
        ).first?.invariant, .spellingRowPlacement)
    }

    func testTerminalAtBottomAndNoSnapBackFail() throws {
        let rows = try XCTUnwrap(PaneRowsProbe("40/68/33 held=0 sets=1 unheld=1"))
        XCTAssertEqual(ComposerLayoutChecker.checkTerminalAtBottom(rows: rows, expected: true)?.invariant, .terminalAtBottom)
        XCTAssertNil(ComposerLayoutChecker.checkTerminalAtBottom(rows: rows, expected: false))
        XCTAssertNil(ComposerLayoutChecker.checkNoSnapBack(events: LayoutLogEvent.parse(events)))
        let snapBack = LayoutLogEvent.parse("12 anchor.restored row=40\n13 redraw.place")
        XCTAssertTrue(ComposerLayoutChecker.checkNoSnapBack(events: snapBack)?.detail.contains("anchor.restored") == true)
    }

    /// The agent's drawer floats over the keyboard by the system sheet's inset; its composer under the keyboard
    /// fails.
    func testTheAgentComposerSitsInItsDrawerAboveTheKeyboard() {
        var snapshot = cleanKeyboardUp()
        snapshot.composer = CGRect(x: 17.6, y: 450.9, width: 366.8, height: 105.6)
        snapshot.field = CGRect(x: 28.2, y: 473.9, width: 345.7, height: 34.6)
        snapshot.controls = [
            ControlFrame(identifier: "agent.composer.send", frame: CGRect(x: 339.3, y: 510.4, width: 42.2, height: 42.2), isHittable: true),
            ControlFrame(identifier: "agent.composer.mic", frame: CGRect(x: 295.1, y: 510.4, width: 42.2, height: 42.2), isHittable: true),
        ]
        let expect = LayoutExpectations(composerOpen: true, keyboardUp: true)
        XCTAssertEqual(ComposerLayoutChecker.violations(in: snapshot, surface: .agent, since: mark, expect: expect), [])
        // The drawer holding the keyboard hides the terminal's probes; its own layout is checked without them.
        var hidden = snapshot
        hidden.safeAreaBottom = nil
        let alone = LayoutExpectations(
            composerOpen: true, keyboardUp: true, allowedViewportMoves: nil, forbidsTmuxResize: false
        )
        XCTAssertEqual(ComposerLayoutChecker.violations(in: hidden, surface: .agent, since: mark, expect: alone), [])
        snapshot.composer = snapshot.composer?.offsetBy(dx: 0, dy: 30)
        let found = ComposerLayoutChecker.violations(in: snapshot, surface: .agent, since: mark, expect: expect)
        XCTAssertTrue(invariants(found).isSuperset(of: [.composerSitsOnKeyboard, .composerAboveKeyboard]), "\(found)")
    }

    // MARK: Fix round 1

    /// The app's inset placed the composer 8 pt lower than the keyboard's real top (566 on iOS 26.3 portrait):
    /// the composer sits on the app's edge as usual, so only the keyboard element can tell. Before the cross-check
    /// this passed checks 1 to 3, since the keys' plane starts 17 pt lower still.
    func testAComposerEightPointsBehindTheKeyboardFails() {
        var snapshot = cleanKeyboardUp()
        snapshot.safeAreaBottom = 300
        snapshot.composer = CGRect(x: 8, y: 462, width: 386, height: 110)
        snapshot.field = CGRect(x: 19, y: 486, width: 364, height: 36)
        snapshot.controls = controls(rowTop: 524)
        let found = violations(snapshot).filter { [.composerSitsOnKeyboard, .keyboardReferenceAgrees].contains($0.invariant) }
        XCTAssertEqual(found.count, 2, "\(found)")
        XCTAssertTrue(
            found.contains {
                $0.invariant == .keyboardReferenceAgrees
                    && $0.detail.contains("the app's keyboard edge 574.0 (its inset) isn't the keyboard's top 566.0")
            },
            "\(found)"
        )
        XCTAssertTrue(found.contains { $0.detail.contains("the composer's bottom 572.0 is -6.0 pt above the keyboard's top") }, "\(found)")
    }

    /// The same step laid out right: the app's edge is the keyboard's real top and the composer sits 2 pt above.
    func testTheComposerOnTheKeyboardsRealTopPasses() {
        let snapshot = cleanKeyboardUp()
        XCTAssertEqual(snapshot.screen.maxY - CGFloat(snapshot.safeAreaBottom ?? 0), 566)
        XCTAssertEqual(ComposerLayoutChecker.keyboardTop(in: snapshot), 566)
        XCTAssertEqual(violations(snapshot), [])
    }

    /// iOS 18.6 (iPhone 16 Pro) as measured: the keyboard element's top is the keyboard's top, and the spelling row
    /// sits on it, outside the element.
    func testIOS18LayoutsPassWithTheSpellingRowOutsideTheKeyboardElement() {
        var snapshot = cleanKeyboardUp()
        snapshot.systemMajorVersion = 18
        snapshot.safeAreaBottom = 291
        snapshot.composer = CGRect(x: 8, y: 471, width: 386, height: 110)
        snapshot.field = CGRect(x: 19, y: 495, width: 364, height: 36)
        snapshot.controls = controls(rowTop: 533)
        snapshot.agentDock = CGRect(x: 306, y: 414, width: 44, height: 46)
        XCTAssertEqual(violations(snapshot), [])

        snapshot.safeAreaBottom = 337
        snapshot.spellingRow = CGRect(x: 0, y: 537, width: 402, height: 46)
        snapshot.composer = CGRect(x: 8, y: 425, width: 386, height: 110)
        snapshot.field = CGRect(x: 19, y: 449, width: 364, height: 36)
        snapshot.controls = controls(rowTop: 487)
        snapshot.agentDock = CGRect(x: 306, y: 368, width: 44, height: 46)
        XCTAssertEqual(violations(snapshot), [])

        // Read with iOS 26's offset, the same frames put the row 17 pt into the keys.
        snapshot.systemMajorVersion = 26
        XCTAssertTrue(invariants(violations(snapshot)).contains(.spellingRowPlacement))
    }

    func testTheKeyboardFrameOffsetFollowsTheSystemAndOrientation() {
        let landscape = CGRect(x: 0, y: 0, width: 874, height: 402)
        XCTAssertEqual(ComposerLayoutChecker.keyboardFrameOffset(systemMajorVersion: 26, screen: screen), 17)
        XCTAssertEqual(ComposerLayoutChecker.keyboardFrameOffset(systemMajorVersion: 26, screen: landscape), 0)
        XCTAssertEqual(ComposerLayoutChecker.keyboardFrameOffset(systemMajorVersion: 18, screen: screen), 0)
        XCTAssertEqual(ComposerLayoutChecker.keyboardFrameOffset(systemMajorVersion: 18, screen: landscape), 0)
    }

    /// iOS 26.3 landscape, settled 4 s after rotating with the spelling row up: the app's edge (242) is the row's
    /// bottom, not its top, so the cross-check names it.
    func testTheCrossCheckFlagsAnInsetThatLeavesOutTheSpellingRow() {
        let violation = ComposerLayoutChecker.checkKeyboardInsetMatchesKeyboard(
            insetEdge: 242, keyboardTop: 238, spellingRow: CGRect(x: 0, y: 196, width: 874, height: 46)
        )
        XCTAssertEqual(violation?.invariant, .keyboardReferenceAgrees)
        XCTAssertNil(ComposerLayoutChecker.checkKeyboardInsetMatchesKeyboard(
            insetEdge: 192, keyboardTop: 238, spellingRow: CGRect(x: 0, y: 192, width: 874, height: 46)
        ))
    }

    func testAMarkBeforeAnyEventStillCatchesADroppedWindow() {
        var snapshot = cleanKeyboardUp()
        snapshot.oldestKeptEvent = 5
        let found = ComposerLayoutChecker.violations(
            in: snapshot, surface: .terminal, since: LayoutMark(eventNumber: 0, unheldViewportMoves: 3), expect: keyboardUp
        )
        XCTAssertEqual(invariants(found), [.noTmuxResize], "\(found)")
        XCTAssertTrue(found.allSatisfy(\.isUncheckable))
    }

    func testMissingEventsAreFiledUnderTheCheckThatNeededThem() {
        var snapshot = cleanKeyboardUp()
        snapshot.events = nil
        var snapBackOnly = keyboardUp
        snapBackOnly.forbidsTmuxResize = false
        snapBackOnly.forbidsSnapBack = true
        XCTAssertEqual(invariants(violations(snapshot, snapBackOnly)), [.noSnapBack])
        var both = snapBackOnly
        both.forbidsTmuxResize = true
        XCTAssertEqual(invariants(violations(snapshot, both)), [.noTmuxResize, .noSnapBack])
    }

    func testTheHistoryKeyIsRequiredUnlessTheStepSetsItsOwnRow() {
        var snapshot = cleanKeyboardUp()
        snapshot.controls.removeLast()
        let found = violations(snapshot)
        XCTAssertEqual(invariants(found), [.controlRowHittable])
        XCTAssertTrue(found[0].detail.contains("terminal.composer.item.0 is missing"), "\(found)")
        var ownRow = keyboardUp
        ownRow.requiresHistoryKey = false
        XCTAssertEqual(violations(snapshot, ownRow), [])

        snapshot = cleanKeyboardUp()
        let item = snapshot.controls.removeLast()
        snapshot.controls.append(ControlFrame(identifier: item.identifier, frame: item.frame, isHittable: true, label: "Esc"))
        XCTAssertTrue(violations(snapshot).contains { $0.detail.contains("is \"Esc\", not \"Shell History\"") })
        XCTAssertEqual(violations(snapshot, ownRow), [])
    }

    // MARK: Landscape

    private let landscape = CGRect(x: 0, y: 0, width: 874, height: 402)

    /// The terminal composer open with the keyboard up in landscape on an iPhone 17 Pro, iOS 26.3, with perf-31's
    /// 5dbf4009, as measured: the keyboard element (live) at (75, 238, 724x162), the app's inset 160 (edge 242,
    /// 4 pt short of it), the composer standing on that edge with its bottom 2 pt over the keys' top.
    private func cleanLandscape() -> LayoutSnapshot {
        LayoutSnapshot(
            screen: landscape,
            composer: CGRect(x: 70, y: 130, width: 734, height: 110),
            field: CGRect(x: 81, y: 154, width: 712, height: 36),
            controls: [
                ControlFrame(identifier: "terminal.composer.send", frame: CGRect(x: 757, y: 192, width: 44, height: 44), isHittable: true),
                ControlFrame(identifier: "terminal.composer.mic", frame: CGRect(x: 711, y: 192, width: 44, height: 44), isHittable: true),
                ControlFrame(identifier: "terminal.composer.attachments", frame: CGRect(x: 73, y: 192, width: 44, height: 44), isHittable: true),
                ControlFrame(
                    identifier: "terminal.composer.item.0", frame: CGRect(x: 119, y: 191, width: 57, height: 46),
                    isHittable: true, label: "Shell History"
                ),
            ],
            keyboard: CGRect(x: 75, y: 238, width: 724, height: 162),
            safeAreaBottom: 160,
            spellingRow: nil,
            toolbar: nil,
            agentDock: nil,
            agentDrawer: nil,
            rows: PaneRowsProbe(rowsAtBottom),
            document: nil,
            events: LayoutLogEvent.parse(events).filter { $0.number > 10 },
            oldestKeptEvent: 9,
            serverFollowsClientSize: true
        )
    }

    private let landscapeKeyboardUp = LayoutExpectations(composerOpen: true, keyboardUp: true)

    func testTheMeasuredLandscapeLayoutsPass() {
        XCTAssertEqual(violations(cleanLandscape(), landscapeKeyboardUp), [])

        // The spelling row up, as measured: the row (0, 194, 874x44) on the keyboard, the inset exact (208).
        var snapshot = cleanLandscape()
        snapshot.safeAreaBottom = 208
        snapshot.spellingRow = CGRect(x: 0, y: 194, width: 874, height: 44)
        snapshot.composer = CGRect(x: 70, y: 82, width: 734, height: 110)
        snapshot.field = CGRect(x: 81, y: 106, width: 712, height: 36)
        snapshot.controls = snapshot.controls.map {
            ControlFrame(identifier: $0.identifier, frame: $0.frame.offsetBy(dx: 0, dy: -48), isHittable: true, label: $0.label)
        }
        XCTAssertEqual(violations(snapshot, landscapeKeyboardUp), [])
    }

    /// Landscape allows the composer's bottom 3 pt past the keyboard's top, and no more; portrait allows none.
    func testTheLandscapeComposerMayReachThreePointsPastTheKeyboardAndNoFurther() {
        XCTAssertEqual(ComposerLayoutChecker.landscapeComposerReach(screen: landscape), 3)
        XCTAssertEqual(ComposerLayoutChecker.landscapeComposerReach(screen: screen), 0)

        var snapshot = cleanLandscape()
        snapshot.composer = CGRect(x: 70, y: 131, width: 734, height: 110)
        XCTAssertEqual(violations(snapshot, landscapeKeyboardUp), [], "3 pt past the top")
        snapshot.composer = CGRect(x: 70, y: 133, width: 734, height: 110)
        XCTAssertEqual(
            invariants(violations(snapshot, landscapeKeyboardUp)), [.composerSitsOnKeyboard, .composerAboveKeyboard],
            "5 pt past the top"
        )

        // The same 2 pt reach in portrait fails: there the inset is exact (566) and the composer stands 2 pt above it.
        var portrait = cleanKeyboardUp()
        portrait.composer = CGRect(x: 8, y: 458, width: 386, height: 110)
        XCTAssertEqual(
            invariants(violations(portrait)).intersection([.composerSitsOnKeyboard, .composerAboveKeyboard]),
            [.composerSitsOnKeyboard, .composerAboveKeyboard]
        )
    }

    /// The inset may fall the measured 4 pt short of the keyboard in landscape, not more, and never over it.
    func testTheLandscapeInsetMayFallFourPointsShortOfTheKeyboard() {
        var snapshot = cleanLandscape()
        snapshot.safeAreaBottom = 155
        XCTAssertTrue(invariants(violations(snapshot, landscapeKeyboardUp)).contains(.keyboardReferenceAgrees), "9 pt short")
        snapshot.safeAreaBottom = 170
        XCTAssertTrue(invariants(violations(snapshot, landscapeKeyboardUp)).contains(.keyboardReferenceAgrees), "6 pt over")
        // Portrait is exact: a 4 pt shortfall fails there.
        XCTAssertNotNil(ComposerLayoutChecker.checkKeyboardInsetMatchesKeyboard(insetEdge: 570, keyboardTop: 566, spellingRow: nil))
    }

    /// Task 3's landscape step: the keyboard read from `app.snapshot()` is unturned, (2, 75, 162x724), so its top
    /// of 75 failed every check. The reference check names it under its own invariant, which only a step naming that
    /// invariant can expect.
    func testAnUnturnedLandscapeKeyboardFrameFailsTheReferenceCheck() {
        var snapshot = cleanLandscape()
        snapshot.keyboard = CGRect(x: 2, y: 75, width: 162, height: 724)
        let found = violations(snapshot, landscapeKeyboardUp)
        XCTAssertTrue(found.contains {
            $0.invariant == .keyboardReferenceAgrees && $0.detail.contains("isn't a keyboard on the screen")
        }, "\(found)")
        XCTAssertTrue(LayoutInvariant.keyboardReferenceAgrees.isNeverExpected)
        XCTAssertFalse(LayoutInvariant.composerSitsOnKeyboard.isNeverExpected)
        let gap = LayoutExpectations(
            composerOpen: true, keyboardUp: true, toleratedFailures: [.keyboardReferenceAgrees: "the app's inset"]
        )
        XCTAssertTrue(gap.names(.keyboardReferenceAgrees))
        XCTAssertFalse(gap.names(.composerSitsOnKeyboard))
        XCTAssertFalse(landscapeKeyboardUp.names(.keyboardReferenceAgrees))
        XCTAssertNil(ComposerLayoutChecker.checkKeyboardFrameIsUpright(keyboard: CGRect(x: 75, y: 238, width: 724, height: 162), screen: landscape))
        XCTAssertNil(ComposerLayoutChecker.checkKeyboardFrameIsUpright(keyboard: keyboard, screen: screen))
    }
}
