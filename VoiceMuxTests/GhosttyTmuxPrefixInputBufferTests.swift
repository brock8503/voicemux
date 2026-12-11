import XCTest
@testable import VoiceMux

final class GhosttyTmuxPrefixInputBufferTests: XCTestCase {
    func testNormalTextSubmitsImmediately() {
        var buffer = GhosttyTmuxPrefixInputBuffer()

        XCTAssertEqual(buffer.handleText("ls\r"), .submit("ls\r"))
    }

    func testPrefixArmsBufferWithFlushToken() {
        var buffer = GhosttyTmuxPrefixInputBuffer()

        XCTAssertEqual(
            buffer.handleText(GhosttyTmuxPrefixInputBuffer.defaultPrefixInput),
            .armPrefix(token: 1)
        )
    }

    func testPendingPrefixWithNormalTextSubmitsCombinedInputAndInvalidatesToken() {
        var buffer = GhosttyTmuxPrefixInputBuffer()
        XCTAssertEqual(
            buffer.handleText(GhosttyTmuxPrefixInputBuffer.defaultPrefixInput),
            .armPrefix(token: 1)
        )

        XCTAssertEqual(buffer.handleText("c"), .submit("\u{2}c"))
        XCTAssertNil(buffer.flushPendingInput(matching: 1))
    }

    func testPendingPrefixWithBracketRequestsCopyModeFallbackAndInvalidatesToken() {
        var buffer = GhosttyTmuxPrefixInputBuffer()
        XCTAssertEqual(
            buffer.handleText(GhosttyTmuxPrefixInputBuffer.defaultPrefixInput),
            .armPrefix(token: 1)
        )

        XCTAssertEqual(buffer.handleText("["), .enterCopyMode(fallbackInput: "\u{2}["))
        XCTAssertNil(buffer.flushPendingInput(matching: 1))
    }

    func testCurrentTokenFlushReturnsPendingPrefixAndClearsBuffer() {
        var buffer = GhosttyTmuxPrefixInputBuffer()
        XCTAssertEqual(
            buffer.handleText(GhosttyTmuxPrefixInputBuffer.defaultPrefixInput),
            .armPrefix(token: 1)
        )

        XCTAssertEqual(buffer.flushPendingInput(matching: 1), GhosttyTmuxPrefixInputBuffer.defaultPrefixInput)
        XCTAssertNil(buffer.flushPendingInput())
    }

    func testStaleTokenFlushReturnsNilWithoutClearingCurrentPendingPrefix() {
        var buffer = GhosttyTmuxPrefixInputBuffer()
        XCTAssertEqual(
            buffer.handleText(GhosttyTmuxPrefixInputBuffer.defaultPrefixInput),
            .armPrefix(token: 1)
        )
        XCTAssertEqual(buffer.flushPendingInput(matching: 1), GhosttyTmuxPrefixInputBuffer.defaultPrefixInput)
        XCTAssertEqual(
            buffer.handleText(GhosttyTmuxPrefixInputBuffer.defaultPrefixInput),
            .armPrefix(token: 3)
        )

        XCTAssertNil(buffer.flushPendingInput(matching: 1))
        XCTAssertEqual(buffer.flushPendingInput(matching: 3), GhosttyTmuxPrefixInputBuffer.defaultPrefixInput)
    }

    func testUnconditionalFlushReturnsPendingPrefixAndInvalidatesToken() {
        var buffer = GhosttyTmuxPrefixInputBuffer()
        XCTAssertEqual(
            buffer.handleText(GhosttyTmuxPrefixInputBuffer.defaultPrefixInput),
            .armPrefix(token: 1)
        )

        XCTAssertEqual(buffer.flushPendingInput(), GhosttyTmuxPrefixInputBuffer.defaultPrefixInput)
        XCTAssertNil(buffer.flushPendingInput(matching: 1))
    }

    func testSecondPrefixAfterConsumedStateArmsFreshToken() {
        var buffer = GhosttyTmuxPrefixInputBuffer()
        XCTAssertEqual(
            buffer.handleText(GhosttyTmuxPrefixInputBuffer.defaultPrefixInput),
            .armPrefix(token: 1)
        )
        XCTAssertEqual(buffer.handleText("c"), .submit("\u{2}c"))

        XCTAssertEqual(
            buffer.handleText(GhosttyTmuxPrefixInputBuffer.defaultPrefixInput),
            .armPrefix(token: 3)
        )
    }

    // MARK: The server's own prefix table

    private let table = TmuxPrefixKeyTable.parse(
        prefix: "C-a",
        prefix2: "None",
        repeatTime: "500",
        listKeys: """
        bind-key    -T prefix       |                      split-window -h
        bind-key    -T prefix       c                      new-window
        bind-key    -T prefix       [                      copy-mode
        bind-key -r -T prefix       Left                   select-pane -L
        bind-key -r -T prefix       n                      next-window
        """
    )

    private func binding(_ name: String) -> TmuxKeyBinding? {
        TmuxKey(tmuxName: name).flatMap(table.binding(for:))
    }

    func testTheServersPrefixArmsAndItsKeyRunsTheBinding() {
        var buffer = GhosttyTmuxPrefixInputBuffer()
        XCTAssertEqual(buffer.handleText("\u{1}", keyTable: table, now: 0), .armPrefix(token: 1))
        XCTAssertEqual(buffer.handleText("|", keyTable: table, now: 0.1), .runBinding(binding("|")!))
        XCTAssertNil(buffer.flushPendingInput(matching: 1))
        XCTAssertEqual(buffer.handleText("|", keyTable: table, now: 0.2), .submit("|"))
    }

    func testCtrlBGoesToThePaneWhenThePrefixIsCtrlA() {
        var buffer = GhosttyTmuxPrefixInputBuffer()
        XCTAssertEqual(buffer.handleText("\u{2}", keyTable: table, now: 0), .submit("\u{2}"))
        XCTAssertEqual(buffer.handleText("c", keyTable: table, now: 0), .submit("c"))
    }

    func testAnUnboundKeyAfterThePrefixIsDropped() {
        var buffer = GhosttyTmuxPrefixInputBuffer()
        _ = buffer.handleText("\u{1}", keyTable: table, now: 0)
        XCTAssertEqual(buffer.handleText("z", keyTable: table, now: 0), .dropKey)
        XCTAssertEqual(buffer.handleText("z", keyTable: table, now: 0), .submit("z"))
    }

    func testTextThatIsNotOneKeyGoesOnWithThePrefixAsTyped() {
        var buffer = GhosttyTmuxPrefixInputBuffer()
        _ = buffer.handleText("\u{1}", keyTable: table, now: 0)
        XCTAssertEqual(buffer.handleText("hello", keyTable: table, now: 0), .submit("\u{1}hello"))
    }

    func testALonePrefixStillFlushesToThePane() {
        var buffer = GhosttyTmuxPrefixInputBuffer()
        XCTAssertEqual(buffer.handleText("\u{1}", keyTable: table, now: 0), .armPrefix(token: 1))
        XCTAssertEqual(buffer.flushPendingInput(matching: 1), "\u{1}")
    }

    func testARepeatableBindingRunsAgainWithinRepeatTime() {
        var buffer = GhosttyTmuxPrefixInputBuffer()
        _ = buffer.handleText("\u{1}", keyTable: table, now: 0)
        XCTAssertEqual(buffer.handleText("n", keyTable: table, now: 0.1), .runBinding(binding("n")!))
        XCTAssertEqual(buffer.handleText("n", keyTable: table, now: 0.5), .runBinding(binding("n")!))
        XCTAssertEqual(buffer.handleText("n", keyTable: table, now: 0.9), .runBinding(binding("n")!))
        XCTAssertEqual(buffer.handleText("n", keyTable: table, now: 1.5), .submit("n"))
    }

    func testAnotherKeyEndsTheRepeatAndGoesToThePane() {
        var buffer = GhosttyTmuxPrefixInputBuffer()
        _ = buffer.handleText("\u{1}", keyTable: table, now: 0)
        _ = buffer.handleText("n", keyTable: table, now: 0.1)
        XCTAssertEqual(buffer.handleText("c", keyTable: table, now: 0.2), .submit("c"))
        XCTAssertEqual(buffer.handleText("n", keyTable: table, now: 0.3), .submit("n"))
    }

    func testANonRepeatableBindingDoesNotRepeat() {
        var buffer = GhosttyTmuxPrefixInputBuffer()
        _ = buffer.handleText("\u{1}", keyTable: table, now: 0)
        _ = buffer.handleText("c", keyTable: table, now: 0.1)
        XCTAssertEqual(buffer.handleText("c", keyTable: table, now: 0.2), .submit("c"))
    }

    func testAKeyEventAfterThePrefixRunsItsBindingAndRepeats() throws {
        var buffer = GhosttyTmuxPrefixInputBuffer()
        let left = try XCTUnwrap(TmuxKey(tmuxName: "Left"))
        XCTAssertNil(buffer.handleKey(left, keyTable: table, now: 0))
        _ = buffer.handleText("\u{1}", keyTable: table, now: 0)
        XCTAssertEqual(buffer.handleKey(left, keyTable: table, now: 0.1), .runBinding(binding("Left")!))
        XCTAssertEqual(buffer.handleKey(left, keyTable: table, now: 0.3), .runBinding(binding("Left")!))
        XCTAssertNil(buffer.handleKey(left, keyTable: table, now: 2))
    }

    func testAnUnboundKeyEventAfterThePrefixIsDropped() throws {
        var buffer = GhosttyTmuxPrefixInputBuffer()
        _ = buffer.handleText("\u{1}", keyTable: table, now: 0)
        XCTAssertEqual(buffer.handleKey(try XCTUnwrap(TmuxKey(tmuxName: "F5")), keyTable: table, now: 0), .dropKey)
    }
}

