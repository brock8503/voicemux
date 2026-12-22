import UIKit
import WebKit
import XCTest
@testable import VoiceMux

/// The preview drawer a tap or a hold on a printed path or address opens (was VoiceMuxAppUITests' preview drawer
/// tests): only its top bar moves it, a long page scrolls under a drag, its header buttons match in every drawer,
/// and a path or address a program wrapped opens whole. The terminal is the simulated tmux's, printing copies of a
/// wrapped path (`VOICEMUX_UI_TEST_TMUX_WRAPPED_PATH`), with stand-in previews; taps, holds and drags are touches.
@MainActor
final class PreviewDrawerAppTests: XCTestCase {
    private static let title = "terminal.preview.title"
    private static let content = "terminal.preview.content"
    private static let wrappedPathFolder =
        "/home/demo/projects/voicemux/VoiceMuxApp/Sources/Preview/Components/Sheets/Drawer"
    private static let wrappedPathName = "TerminalPreviewWrappedPathFixture.swift"
    private static let address =
        "https://example.com/voicemux/docs/guides/previews/opening-a-printed-address?tab=drawer&step=2"

    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    /// A drag down or up inside what the drawer shows is the content's, and the drawer stays at its height; the same
    /// drags on the title row grow it and then close it.
    func testOnlyThePreviewsTopBarMovesTheDrawer() {
        guard let terminal = launchWithAWrappedPath(wrapsItself: false) else { return }
        TouchDriver.tap(at: point(in: terminal, x: 0.15, y: 0.30))
        guard AXDriver.waitFor(Self.title, timeout: 5) != nil else { return XCTFail("no preview opened") }
        guard let content = AXDriver.waitFor(Self.content, timeout: 5)?.accessibilityFrame else {
            return XCTFail("no preview content")
        }
        AppHarness.spin(timeout: 1)
        let top = titleTop()
        XCTAssertGreaterThan(top, terminal.height * 0.3, "The drawer opens at half height.")

        let middle = point(in: content, x: 0.5, y: 0.3)
        TouchDriver.drag(from: middle, to: CGPoint(x: middle.x, y: middle.y + 400))
        AppHarness.spin(timeout: 1)
        XCTAssertNotNil(AXDriver.find(Self.title), "a drag down inside the content closed the drawer")
        XCTAssertEqual(titleTop(), top, accuracy: 2, "a drag down inside the content moved the drawer")
        AppHarness.attachScreenshot("after-a-drag-down-in-the-content", to: self)

        TouchDriver.drag(from: middle, to: CGPoint(x: middle.x, y: middle.y - 300))
        AppHarness.spin(timeout: 1)
        XCTAssertEqual(titleTop(), top, accuracy: 2, "a drag up inside the content grew the drawer")

        let bar = titleCenter()
        TouchDriver.drag(from: bar, to: CGPoint(x: bar.x, y: bar.y - 400))
        AppHarness.spin(timeout: 1)
        XCTAssertLessThan(titleTop(), top - 100, "a drag up on the title row didn't grow the drawer")
        AppHarness.attachScreenshot("grown-from-the-title-row", to: self)
        // A long drag down on the title row closes it, from full height in one drag or two.
        swipeDrawerDown()
        if !AXDriver.waitForAbsence(Self.title, timeout: 3) { swipeDrawerDown() }
        XCTAssertTrue(AXDriver.waitForAbsence(Self.title, timeout: 5), "the title row didn't close the drawer")
    }

    /// A drag inside a preview long enough to scroll scrolls it, and the drawer keeps its height: up moves the page
    /// on, down takes it back to its top and, once there, stops rather than pulling the drawer down. The page's place
    /// is its web view's scroll offset (the UI test read its first line's frame, which moves with it).
    func testADragInsideALongPreviewScrollsThePageNotTheDrawer() {
        guard let terminal = launchWithAWrappedPath(
            wrapsItself: false, environment: ["VOICEMUX_UI_TEST_PREVIEW_STUB_LINES": "120"]
        ) else { return }
        TouchDriver.tap(at: point(in: terminal, x: 0.15, y: 0.30))
        guard AXDriver.waitFor(Self.title, timeout: 5) != nil else { return XCTFail("no preview opened") }
        guard let content = AXDriver.waitFor(Self.content, timeout: 5)?.accessibilityFrame else {
            return XCTFail("no preview content")
        }
        var page: UIScrollView?
        // The first web preview in a run waits for WebKit's content process to start, which took 6 s on a loaded
        // M4 (t6b); the drag below is what's tested, not how soon the page loads.
        let loaded = AppHarness.spin(timeout: 15) {
            page = pageScrollView()
            return page.map { $0.contentSize.height > $0.bounds.height * 2 } ?? false
        }
        guard loaded, let page else { return XCTFail("the long preview didn't load") }
        AppHarness.spin(timeout: 1)
        let top = titleTop()
        let pageTop = page.contentOffset.y

        let middle = point(in: content, x: 0.5, y: 0.7)
        TouchDriver.drag(from: middle, to: CGPoint(x: middle.x, y: middle.y - 250))
        AppHarness.spin(timeout: 1.5)
        XCTAssertEqual(titleTop(), top, accuracy: 2, "a drag up inside the page moved the drawer")
        XCTAssertGreaterThan(page.contentOffset.y, pageTop + 100, "a drag up inside the page didn't scroll it")
        AppHarness.attachScreenshot("scrolled-on", to: self)

        // Back to the top and on past it in one drag, then again from the top.
        let upper = point(in: content, x: 0.5, y: 0.2)
        for drag in 0..<2 {
            TouchDriver.drag(from: upper, to: CGPoint(x: upper.x, y: upper.y + 450))
            AppHarness.spin(timeout: 1.5)
            XCTAssertNotNil(AXDriver.find(Self.title), "drag \(drag) down inside the page closed the drawer")
            XCTAssertEqual(titleTop(), top, accuracy: 2, "drag \(drag) down inside the page moved the drawer")
            XCTAssertEqual(page.contentOffset.y, pageTop, accuracy: 2, "drag \(drag) didn't leave the page at its top")
        }
        AppHarness.attachScreenshot("back-at-the-top", to: self)
    }

    /// The preview drawer's header buttons are the same 36 pt circles in every drawer, a file's and an address's, in
    /// a dark theme and a light one, and a server's localhost address shows its page's title over its host and port,
    /// with no share or Safari.
    func testThePreviewDrawersHeaderButtonsMatch() {
        var offSize: [String] = []
        var sizes: Set<Int> = []
        for theme in ["dracula", "latte"] {
            guard let terminal = launchWithAWrappedPath(wrapsItself: true, environment: themed(theme)) else { return }
            TouchDriver.tap(at: point(in: terminal, x: 0.15, y: 0.30))
            XCTAssertNotNil(AXDriver.waitFor(Self.title, timeout: 5), "no file drawer in \(theme)")
            XCTAssertNotNil(AXDriver.waitFor(Self.content, timeout: 5), "no file drawer content in \(theme)")
            // The page draws a moment after its view is there.
            AppHarness.spin(timeout: 3)
            AppHarness.attachScreenshot("drawer-file-\(theme)", to: self)
            offSize += buttonsOffSize(["terminal.preview.share", "terminal.preview.refresh"], "file, \(theme)", &sizes)
        }

        guard let terminal = launchWithAWrappedPath(
            wrapsItself: true, text: Self.address, environment: themed("dracula")
        ) else { return }
        TouchDriver.tap(at: point(in: terminal, x: 0.15, y: 0.30))
        XCTAssertNotNil(AXDriver.waitFor("terminal.preview.urlBar", timeout: 5), "no address drawer")
        AppHarness.spin(timeout: 1)
        AppHarness.attachScreenshot("drawer-address-dracula", to: self)
        offSize += buttonsOffSize(
            ["terminal.preview.openInSafari", "terminal.preview.share", "terminal.preview.refresh"], "address", &sizes
        )

        // A server's localhost address: the page's title over its host and port, the whole address in the bar and a
        // reload beside it; no share or Safari, which the phone can't reach the server's localhost with.
        let local = "http://localhost:8765/index.html?tab=drawer&step=2"
        guard let localTerminal = launchWithAWrappedPath(
            wrapsItself: true, text: local, environment: themed("dracula")
        ) else { return }
        TouchDriver.tap(at: point(in: localTerminal, x: 0.15, y: 0.30))
        guard let bar = AXDriver.waitFor("terminal.preview.urlBar", timeout: 5) else {
            return XCTFail("no address bar in the localhost drawer")
        }
        XCTAssertEqual(bar.accessibilityLabel, local)
        XCTAssertNotNil(AXDriver.waitFor(Self.title, timeout: 5))
        let titled = AppHarness.spin(timeout: 10) { titleLabel().contains("Local test page") }
        XCTAssertTrue(titled, "the page's title: \(titleLabel())")
        XCTAssertTrue(titleLabel().contains("localhost:8765"), "the host and port under it: \(titleLabel())")
        XCTAssertNil(AXDriver.find("terminal.preview.share"), "share in the localhost drawer")
        XCTAssertNil(AXDriver.find("terminal.preview.openInSafari"), "Safari in the localhost drawer")
        AppHarness.spin(timeout: 1)
        AppHarness.attachScreenshot("drawer-localhost-dracula", to: self)
        offSize += buttonsOffSize(["terminal.preview.refresh"], "localhost", &sizes)
        XCTAssertEqual(offSize, [], "every header button a 36 pt circle")
        XCTAssertEqual(sizes.count, 1, "every drawer's buttons the same size, in tenths of a point: \(sizes)")
    }

    /// A hold on a path selects all of it, over every row it wraps onto, with only Preview and Copy to choose.
    func testAHoldOnAWrappedPathSelectsItWholeWithPreviewAndCopy() {
        guard let terminal = launchWithAWrappedPath(wrapsItself: true) else { return }
        TouchDriver.longPress(at: point(in: terminal, x: 0.15, y: 0.30), duration: 1.0)
        guard let preview = AXDriver.waitForSettled("Preview", timeout: 5) else {
            return XCTFail("no Preview in the hold's menu: \(AXDriver.treeDescription())")
        }
        XCTAssertNotNil(AXDriver.find("Copy"), "no Copy in the hold's menu")
        // Each item is listed twice in process, as its button and its text.
        XCTAssertEqual(Set(menuItemLabels(around: preview)), ["Copy", "Preview"], "only Preview and Copy")
        AppHarness.attachScreenshot("hold-on-a-wrapped-path", to: self)
        if !preview.accessibilityActivate() {
            let frame = preview.accessibilityFrame
            TouchDriver.tap(at: CGPoint(x: frame.midX, y: frame.midY))
        }
        XCTAssertNotNil(AXDriver.waitFor(Self.title, timeout: 5), "Preview opened no drawer")
        XCTAssertTrue(titleLabel().contains(Self.wrappedPathName), titleLabel())
        XCTAssertTrue(titleLabel().contains(Self.wrappedPathFolder), titleLabel())
    }

    /// A tap on a web address the program wrapped opens it in the drawer, under an address bar showing all of it.
    func testATapOnAWrappedAddressOpensItInTheDrawer() {
        guard let terminal = launchWithAWrappedPath(wrapsItself: true, text: Self.address) else { return }
        TouchDriver.tap(at: point(in: terminal, x: 0.15, y: 0.30))
        guard let bar = AXDriver.waitFor("terminal.preview.urlBar", timeout: 5) else {
            return XCTFail("no web view opened")
        }
        XCTAssertEqual(bar.accessibilityLabel, Self.address)
        XCTAssertNotNil(AXDriver.find("terminal.preview.openInSafari"))
        XCTAssertNotNil(AXDriver.find("terminal.preview.share"))
        AppHarness.spin(timeout: 1)
        AppHarness.attachScreenshot("address-in-the-drawer", to: self)
    }

    // MARK: Launch

    /// Opens a pane full of copies of a 121-character path (or `text`), each wrapped across three rows at the
    /// phone's width, by the terminal or by the program with an indent as Ink does, with stand-in previews; returns
    /// the terminal's frame once its top row shows a copy.
    private func launchWithAWrappedPath(
        wrapsItself: Bool, text: String? = nil, environment: [String: String] = [:]
    ) -> CGRect? {
        launchPreviewTerminal(wrapsItself: wrapsItself, text: text, environment: environment)
        AXDriver.textInput("terminal.screen")?.resignFirstResponder()
        guard let terminal = AXDriver.waitFor("terminal.screen", timeout: 10)?.accessibilityFrame else {
            XCTFail("no terminal screen")
            return nil
        }
        // The pane prints its copies a moment after it attaches, in one output: once its top row has one, all are.
        let prefix = String((text ?? Self.wrappedPathFolder).prefix(16))
        let printedRows = AppHarness.spin(timeout: 10) {
            RedrawAppProbe.rows()?.rows.first?.hasPrefix(prefix) ?? false
        }
        XCTAssertTrue(printedRows, "the top row never showed a copy: \(String(describing: RedrawAppProbe.rows()))")
        return terminal
    }

    private func launchPreviewTerminal(wrapsItself: Bool, text: String? = nil, environment: [String: String]) {
        let printed = text ?? Self.wrappedPathFolder + "/" + Self.wrappedPathName
        AppHarness.launchSeededSimulatorTerminal(environment.merging([
            "VOICEMUX_UI_TEST_TMUX_WINDOWS": #"[{"id":0,"index":0,"name":"window-0","panes":[0]}]"#,
            "VOICEMUX_UI_TEST_TMUX_REDRAW": "",
            "VOICEMUX_UI_TEST_TMUX_WRAPPED_PATH": printed,
            "VOICEMUX_UI_TEST_TMUX_WRAPS_PATH_ITSELF": wrapsItself ? "1" : "0",
            "VOICEMUX_UI_TEST_PREVIEW_STUBS": "1"
        ]) { $1 })
    }

    /// The server's tmux config names the theme, as a user's does.
    private func themed(_ theme: String) -> [String: String] {
        ["VOICEMUX_UI_TEST_TMUX_OPTIONS": #"{"@voicemux-theme":""# + theme + #""}"#]
    }

    // MARK: Instruments

    private func point(in frame: CGRect, x across: CGFloat, y down: CGFloat) -> CGPoint {
        CGPoint(x: frame.minX + frame.width * across, y: frame.minY + frame.height * down)
    }

    private func titleTop() -> CGFloat {
        AXDriver.find(Self.title)?.accessibilityFrame.minY ?? .nan
    }

    private func titleCenter() -> CGPoint {
        let frame = AXDriver.waitForSettled(Self.title, timeout: 5)?.accessibilityFrame ?? .zero
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    private func titleLabel() -> String {
        AXDriver.find(Self.title)?.accessibilityLabel ?? ""
    }

    /// Swipes the drawer away by its header, as a person closes it.
    private func swipeDrawerDown() {
        guard AXDriver.waitFor(Self.title, timeout: 5) != nil else { return XCTFail("The preview sheet should be up.") }
        let start = titleCenter()
        TouchDriver.drag(from: start, to: CGPoint(x: start.x, y: start.y + 600))
    }

    /// The text preview's page: the stand-in document's web view's scroll view.
    private func pageScrollView() -> UIScrollView? {
        (AXDriver.find("terminal.preview.document") as? WKWebView)?.scrollView
    }

    /// The labels of the items in the edit menu that holds `item`: the menu is the nearest view above it holding
    /// more than one labelled element.
    private func menuItemLabels(around item: NSObject) -> [String] {
        var view = (item as? UIView) ?? ((item as? UIAccessibilityElement)?.accessibilityContainer as? UIView)
        while let current = view {
            let labels = AXDriver.labels(inside: current).filter { !$0.isEmpty }
            if labels.count > 1 { return labels }
            view = current.superview
        }
        return item.accessibilityLabel.map { [$0] } ?? []
    }

    /// Each of the drawer's buttons that isn't a 36 pt circle, named. The sheet at half height shows its content a
    /// little under full scale (36 pt reads as 34.6), so a button passes square and no wider than 36 pt; `sizes`
    /// gathers every width, to check they all match.
    private func buttonsOffSize(_ identifiers: [String], _ drawer: String, _ sizes: inout Set<Int>) -> [String] {
        identifiers.compactMap { identifier in
            guard let button = AXDriver.waitFor(identifier, timeout: 5) else {
                return "\(identifier) missing in the \(drawer) drawer"
            }
            let size = button.accessibilityFrame.size
            sizes.insert(Int((size.width * 10).rounded()))
            guard abs(size.width - size.height) > 0.5 || size.width > 36.5 || size.width < 30 else { return nil }
            return "\(identifier) is \(size.width)x\(size.height) in the \(drawer) drawer"
        }
    }
}

// MARK: PreviewDrawerScrollUITests

extension PreviewDrawerAppTests {
    /// The prompt rises above the partially open drawer, follows it back down, then returns to its resting place.
    func testThePromptRisesAboveAPreviewAtHalfHeightAndTheHistoryStillScrolls() throws {
        KeyboardAppProbe.install()
        launchPreviewTerminal(wrapsItself: false, environment: ["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES": "200"])
        XCTAssertTrue(AppHarness.spin(timeout: 10) { self.terminalMarker() != nil }, "no terminal marker")
        XCTAssertNotNil(AXDriver.waitFor("terminal.pane.document", timeout: 10), "no pane document probe")
        if KeyboardAppProbe.isUp {
            let button = try XCTUnwrap(AXDriver.findAll { $0 == "terminal.keyboard" }.first {
                $0.isAccessibilityElement && $0.accessibilityTraits.contains(.button)
            }, "no keyboard button")
            let frame = button.accessibilityFrame
            TouchDriver.tap(at: CGPoint(x: frame.midX, y: frame.midY))
            XCTAssertTrue(KeyboardAppProbe.waitForUp(false, timeout: 5), "the keyboard didn't go down")
        }
        AppHarness.spin(timeout: 2)
        XCTAssertFalse(KeyboardAppProbe.isUp, "the keyboard must be down before measuring the pane")
        let terminal = try XCTUnwrap(terminalMarker()).accessibilityFrame
        let restingBottom = try contentBottomOnScreen()
        AppHarness.attachScreenshot("before-the-preview", to: self)

        TouchDriver.tap(at: point(in: terminal, x: 0.15, y: 0.20))
        _ = try XCTUnwrap(AXDriver.waitFor(Self.title, timeout: 5), "no preview opened")
        AppHarness.spin(timeout: 1.5)
        XCTAssertGreaterThan(titleTop(), terminal.height * 0.3, "the drawer opens at half height")
        XCTAssertGreaterThan(restingBottom, titleTop(), "the pane's bottom wasn't under the drawer to begin with")
        try assertBottomAboveDrawer("the last row stays under the drawer")
        XCTAssertGreaterThan(try document("slide"), 0, "the pane didn't slide")
        AppHarness.attachScreenshot("prompt-above-the-drawer", to: self)

        try scrollBackAndDown(terminal)

        let bar = titleCenter()
        FingerAppDriver.drag(from: bar, to: CGPoint(x: bar.x, y: bar.y - 500), duration: 1, hold: 0.5)
        AppHarness.spin(timeout: 1.5)
        let grown = titleTop()
        AppHarness.attachScreenshot("drawer-grown", to: self)
        let grownBar = titleCenter()
        FingerAppDriver.drag(from: grownBar, to: CGPoint(x: grownBar.x, y: grownBar.y + 350), duration: 1, hold: 0.5)
        AppHarness.spin(timeout: 1.5)
        XCTAssertGreaterThan(titleTop(), grown + 100, "the drawer didn't come back down")
        try assertBottomAboveDrawer("the last row didn't follow the drawer back down")
        AppHarness.attachScreenshot("drawer-half-again", to: self)

        let half = titleCenter()
        TouchDriver.drag(from: half, to: CGPoint(x: half.x, y: half.y + 600), hold: 0.05)
        XCTAssertTrue(AXDriver.waitForAbsence(Self.title, timeout: 5), "the drawer didn't close")
        AppHarness.spin(timeout: 1.5)
        XCTAssertEqual(try document("slide"), 0, "the pane stayed slid with the drawer gone")
        XCTAssertEqual(try contentBottomOnScreen(), restingBottom, accuracy: 1, "the terminal didn't go back")
        AppHarness.attachScreenshot("drawer-closed", to: self)
    }

    /// The clear Terminal marker queried as an other element, not a control sharing its identifier.
    private func terminalMarker() -> NSObject? {
        AXDriver.findAll { $0 == "terminal.screen" }.first { element in
            element.isAccessibilityElement && element.accessibilityLabel == "Terminal"
                && !(element is UIControl) && !(element is UITextInput)
                && element.accessibilityTraits.isDisjoint(with: [.button, .adjustable, .link, .staticText, .image])
        }
    }

    /// The first part of the drag takes the slide back down. The rest scrolls the terminal's history.
    private func scrollBackAndDown(_ terminal: CGRect) throws {
        let liftedOffset = try document("offsetY")
        let above = point(in: terminal, x: 0.5, y: 0.10)
        for _ in 0..<2 {
            FingerAppDriver.drag(from: above, to: CGPoint(x: above.x, y: above.y + 330), duration: 1, hold: 0.15)
            AppHarness.spin(timeout: 1)
        }
        XCTAssertLessThan(try document("offsetY"), liftedOffset - 400, "a drag above the drawer didn't scroll back")
        AppHarness.attachScreenshot("scrolled-back", to: self)
        let lower = point(in: terminal, x: 0.5, y: 0.32)
        for _ in 0..<3 {
            FingerAppDriver.drag(from: lower, to: CGPoint(x: lower.x, y: lower.y - 300), duration: 1, hold: 0.15)
            AppHarness.spin(timeout: 1)
        }
        try assertBottomAboveDrawer("back at the bottom the last row is under the drawer")
        AppHarness.attachScreenshot("back-at-the-bottom", to: self)
    }

    private func document(_ key: String) throws -> CGFloat {
        CGFloat(try XCTUnwrap(RedrawAppProbe.document()[key], "no \(key) in pane document"))
    }

    private func contentBottomOnScreen() throws -> CGFloat {
        try document("screenY") + document("surfaceY") - document("offsetY") + document("contentBottom")
    }

    private func assertBottomAboveDrawer(_ message: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let deadline = Date().addingTimeInterval(5)
        var bottom = try contentBottomOnScreen()
        while bottom > titleTop() + 1, Date() < deadline {
            AppHarness.spin(timeout: 0.2)
            bottom = try contentBottomOnScreen()
        }
        XCTAssertLessThanOrEqual(bottom, titleTop() + 1, message, file: file, line: line)
    }
}
