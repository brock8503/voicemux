import XCTest
@testable import VoiceMux

/// The toast queue: one toast at a time, at the top; it goes after 4 s, or 6 s with an action; the same failure
/// again counts instead of stacking; a burst shows the newest and counts the rest; VoiceOver hears each once.
@MainActor
final class VoiceMuxToastQueueTests: XCTestCase {
    private var clock: ManualClock!
    private var announced: [String] = []
    private var queue: VoiceMuxToastQueue!

    override func setUp() async throws {
        clock = ManualClock()
        announced = []
        queue = VoiceMuxToastQueue(clock: clock) { [unowned self] in announced.append($0) }
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<2000 where !condition() {
            try? await Task.sleep(for: .milliseconds(1))
        }
        return condition()
    }

    /// Lets the queue's timers start waiting, then moves the clock.
    private func advance(_ duration: Duration) async {
        _ = await clock.waitForPendingSleepers(queue.pendingTimers)
        clock.advance(by: duration)
        try? await Task.sleep(for: .milliseconds(20))
    }

    func testAToastLastsFourSecondsOrSixWithAnAction() async {
        queue.post(.error, "Couldn’t split the pane")
        await advance(.milliseconds(3900))
        XCTAssertEqual(queue.current?.message, "Couldn’t split the pane")
        await advance(.milliseconds(200))
        let wentAtFour = await waitUntil { self.queue.current == nil }
        XCTAssertTrue(wentAtFour, "a plain toast outlived 4 s")

        queue.post(.error, "Couldn’t save settings", action: .init(title: "Try Again") {})
        await advance(.milliseconds(5900))
        XCTAssertNotNil(queue.current, "a toast with an action went before 6 s")
        await advance(.milliseconds(200))
        let wentAtSix = await waitUntil { self.queue.current == nil }
        XCTAssertTrue(wentAtSix, "a toast with an action outlived 6 s")
    }

    func testANewToastReplacesTheOneShowing() async {
        queue.post(.error, "Couldn’t split the pane")
        await advance(.seconds(2))
        queue.post(.warning, "Nothing was heard")
        XCTAssertEqual(queue.current?.message, "Nothing was heard")
        XCTAssertEqual(queue.current?.severity, .warning)
        XCTAssertEqual(queue.current?.more, 0)
    }

    func testTheSameMessageTwiceCountsInsteadOfStacking() async {
        queue.post(.error, "Couldn’t split the pane")
        let first = queue.current?.id
        await advance(.seconds(2))
        queue.post(.error, "Couldn’t split the pane")
        XCTAssertEqual(queue.current?.id, first)
        XCTAssertEqual(queue.current?.count, 2)
        XCTAssertEqual(queue.current?.text, "Couldn’t split the pane (2)")
        // The count starts the toast's time again.
        await advance(.milliseconds(3000))
        XCTAssertNotNil(queue.current)
    }

    func testTenFailuresInASecondShowTheNewestAndCountTheRest() {
        for index in 1...10 {
            queue.post(.error, "Couldn’t send file \(index)")
        }
        XCTAssertEqual(queue.current?.message, "Couldn’t send file 10")
        XCTAssertEqual(queue.current?.text, "Couldn’t send file 10 and 9 more")
    }

    func testAnnouncesOncePerToast() async {
        queue.post(.error, "Couldn’t split the pane")
        queue.post(.error, "Couldn’t split the pane")
        XCTAssertEqual(announced, ["Couldn’t split the pane"])
        await advance(.seconds(2))
        queue.post(.warning, "Nothing was heard")
        XCTAssertEqual(announced, ["Couldn’t split the pane", "Nothing was heard"])
    }

    /// Something that worked, such as a copy: no severity, and gone after 2 s.
    func testAConfirmationGoesAfterTwoSeconds() async {
        queue.confirm("Copied")
        XCTAssertNil(queue.current?.severity)
        await advance(.milliseconds(1900))
        XCTAssertEqual(queue.current?.message, "Copied")
        await advance(.milliseconds(200))
        let went = await waitUntil { self.queue.current == nil }
        XCTAssertTrue(went, "a confirmation outlived 2 s")
    }

    func testDismissIfShowingLeavesAnotherToast() {
        queue.post(.error, "Couldn’t split the pane")
        queue.dismiss(ifShowing: "No speech detected. Try again.")
        XCTAssertNotNil(queue.current)
        queue.dismiss(ifShowing: "Couldn’t split the pane")
        XCTAssertNil(queue.current)
    }

    func testDismissTakesItAwayAtOnce() {
        queue.post(.error, "Couldn’t split the pane")
        queue.dismiss()
        XCTAssertNil(queue.current)
    }
}
