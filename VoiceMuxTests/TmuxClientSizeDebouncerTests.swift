import XCTest

@testable import VoiceMux

/// A rotation or a font change reports several sizes as the screen settles; tmux hears only the last, once, after
/// a short quiet, so every pane reprints once instead of once per size.
@MainActor
final class TmuxClientSizeDebouncerTests: XCTestCase {
    private typealias Size = TmuxSessionController.ClientSize

    private let portrait = Size(cols: 50, rows: 33)
    private let halfway = Size(cols: 70, rows: 25)
    private let landscape = Size(cols: 106, rows: 17)

    func testSizesWithinTheQuietSendOnlyTheLast() {
        let clock = ManualClientSizeClock()
        var sent: [(Size, Bool)] = []
        let debouncer = TmuxClientSizeDebouncer(scheduler: clock.scheduler) { sent.append(($0, $1)) }
        debouncer.seed(portrait)

        debouncer.request(halfway)
        clock.advance(by: 0.05)
        debouncer.request(Size(cols: 90, rows: 20))
        clock.advance(by: 0.05)
        debouncer.request(landscape)
        XCTAssertTrue(sent.isEmpty, "a size went out before the quiet")

        clock.advance(by: TmuxClientSizeDebouncer.quiet - 0.001)
        XCTAssertTrue(sent.isEmpty)
        clock.advance(by: 0.002)
        XCTAssertEqual(sent.map(\.0), [landscape])
        XCTAssertEqual(sent.map(\.1), [false])
        clock.advance(by: 1)
        XCTAssertEqual(sent.count, 1)
    }

    /// The keyboard going down and the phone turning, together: one send, of where they ended.
    func testRotationWithTheKeyboardUpSendsOne() {
        let clock = ManualClientSizeClock()
        var sent: [Size] = []
        let debouncer = TmuxClientSizeDebouncer(scheduler: clock.scheduler) { size, _ in sent.append(size) }
        debouncer.seed(Size(cols: 50, rows: 17))

        debouncer.request(portrait)
        clock.advance(by: 0.03)
        debouncer.request(landscape)
        clock.advance(by: 1)

        XCTAssertEqual(sent, [landscape])
    }

    /// Back to the size tmux already has before the quiet ends: nothing goes.
    func testReturningToTheSentSizeSendsNothing() {
        let clock = ManualClientSizeClock()
        var sent: [Size] = []
        let debouncer = TmuxClientSizeDebouncer(scheduler: clock.scheduler) { size, _ in sent.append(size) }
        debouncer.seed(portrait)

        debouncer.request(landscape)
        clock.advance(by: 0.05)
        debouncer.request(portrait)
        clock.advance(by: 1)

        XCTAssertTrue(sent.isEmpty)
    }

    /// A claim of the active viewport (the screen coming back to this client) goes at once and replaces any
    /// size still waiting.
    func testAClaimGoesAtOnceAndReplacesTheWaitingSize() {
        let clock = ManualClientSizeClock()
        var sent: [(Size, Bool)] = []
        let debouncer = TmuxClientSizeDebouncer(scheduler: clock.scheduler) { sent.append(($0, $1)) }
        debouncer.seed(portrait)

        debouncer.request(halfway)
        debouncer.request(landscape, claimActiveViewport: true)
        XCTAssertEqual(sent.map(\.0), [landscape])
        XCTAssertEqual(sent.map(\.1), [true])

        clock.advance(by: 1)
        XCTAssertEqual(sent.count, 1)
    }

    func testStopDropsTheWaitingSize() {
        let clock = ManualClientSizeClock()
        var sent: [Size] = []
        let debouncer = TmuxClientSizeDebouncer(scheduler: clock.scheduler) { size, _ in sent.append(size) }
        debouncer.seed(portrait)

        debouncer.request(landscape)
        debouncer.stop()
        clock.advance(by: 1)
        debouncer.request(halfway)
        clock.advance(by: 1)

        XCTAssertTrue(sent.isEmpty)
    }
}

/// Runs scheduled work when the test moves time past it.
@MainActor
final class ManualClientSizeClock {
    private var now: TimeInterval = 0
    private var pending: [(deadline: TimeInterval, id: Int, work: () -> Void)] = []
    private var nextID = 0

    var scheduler: TmuxClientSizeDebouncer.Scheduler {
        TmuxClientSizeDebouncer.Scheduler { [unowned self] delay, work in
            let id = nextID
            nextID += 1
            pending.append((now + delay, id, work))
            return { [weak self] in self?.pending.removeAll { $0.id == id } }
        }
    }

    func advance(by interval: TimeInterval) {
        now += interval
        while let index = pending.indices.min(by: { pending[$0].deadline < pending[$1].deadline }),
              pending[index].deadline <= now {
            let due = pending.remove(at: index)
            due.work()
        }
    }
}
