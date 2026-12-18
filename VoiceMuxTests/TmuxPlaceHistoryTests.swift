import XCTest
@testable import VoiceMux

/// The places History keeps: where the user was before each place they stayed at for a second.
final class TmuxPlaceHistoryTests: XCTestCase {
    private let server = UUID()
    private let start = Date(timeIntervalSinceReferenceDate: 1000)

    private func place(_ window: Int, pane: Int? = nil, session: String = "main") -> TmuxPlace {
        TmuxPlace(serverID: server, sessionName: session, windowID: "@\(window)", paneID: "%\(pane ?? window)")
    }

    private func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

    /// A history settled at window 0, the first place.
    private func settledAtZero() -> TmuxPlaceHistory {
        var history = TmuxPlaceHistory()
        history.arrive(at: place(0), now: at(0))
        history.settle(now: at(1))
        return history
    }

    func testTheFirstPlaceIsCurrentWithNothingBeforeIt() {
        let history = settledAtZero()
        XCTAssertEqual(history.current, place(0))
        XCTAssertEqual(history.places, [])
        XCTAssertNil(history.flipTarget)
    }

    func testStayingASecondKeepsThePlaceLeft() {
        var history = settledAtZero()
        history.arrive(at: place(1), now: at(5))
        history.settle(now: at(5.9))
        XCTAssertEqual(history.places, [], "not yet a second")
        history.settle(now: at(6))
        XCTAssertEqual(history.current, place(1))
        XCTAssertEqual(history.places, [place(0)])
    }

    func testASwipeThroughWindowsKeepsOnlyWhereItStarted() {
        var history = settledAtZero()
        for (offset, window) in [1, 2, 3, 4].enumerated() {
            history.arrive(at: place(window), now: at(5 + Double(offset) * 0.2))
        }
        history.settle(now: at(7))
        XCTAssertEqual(history.current, place(4))
        XCTAssertEqual(history.places, [place(0)])
    }

    func testAnArrivalAfterASecondSettlesThePlaceBeforeIt() {
        var history = settledAtZero()
        history.arrive(at: place(1), now: at(5))
        history.arrive(at: place(2), now: at(7))
        history.settle(now: at(8))
        XCTAssertEqual(history.places, [place(1), place(0)])
    }

    func testComingBackWithinASecondAddsNothing() {
        var history = settledAtZero()
        history.arrive(at: place(1), now: at(5))
        history.arrive(at: place(0), now: at(5.5))
        history.settle(now: at(9))
        XCTAssertEqual(history.current, place(0))
        XCTAssertEqual(history.places, [])
    }

    func testArrivingAgainWhileStillArrivingKeepsTheFirstTime() {
        var history = settledAtZero()
        history.arrive(at: place(1), now: at(5))
        history.arrive(at: place(1), now: at(5.8))
        history.settle(now: at(6))
        XCTAssertEqual(history.current, place(1), "a topology update on the way in doesn't restart the second")
    }

    func testArrivingWhereItIsAddsNothing() {
        var history = settledAtZero()
        history.arrive(at: place(0), now: at(5))
        history.settle(now: at(9))
        XCTAssertEqual(history.places, [])
    }

    func testAPlaceVisitedAgainMovesToTheTop() {
        var history = settledAtZero()
        for (offset, window) in [1, 2, 0, 3].enumerated() {
            history.arrive(at: place(window), now: at(10 * Double(offset + 1)))
            history.settle(now: at(10 * Double(offset + 1) + 1))
        }
        XCTAssertEqual(history.current, place(3))
        XCTAssertEqual(history.places, [place(0), place(2), place(1)])
    }

    func testPanesInOneWindowArePlacesApart() {
        var history = settledAtZero()
        history.arrive(at: place(0, pane: 7), now: at(5))
        history.settle(now: at(6))
        XCTAssertEqual(history.places, [place(0)])
        XCTAssertEqual(history.flipTarget, place(0))
    }

    func testItKeepsTwentyPlaces() {
        var history = settledAtZero()
        for window in 1...25 {
            history.arrive(at: place(window), now: at(Double(window) * 10))
            history.settle(now: at(Double(window) * 10 + 1))
        }
        XCTAssertEqual(history.places.count, TmuxPlaceHistory.limit)
        XCTAssertEqual(history.places.first, place(24))
        XCTAssertEqual(history.places.last, place(5))
    }

    func testTwoFlipsGoBackAndForth() {
        var history = settledAtZero()
        history.arrive(at: place(1), now: at(5))
        history.settle(now: at(6))
        XCTAssertEqual(history.flipTarget, place(0))
        history.arrive(at: place(0), now: at(10))
        history.settle(now: at(11))
        XCTAssertEqual(history.flipTarget, place(1))
        XCTAssertEqual(history.places, [place(1)])
    }

    func testAFlipBeforeTheSecondGoesBackToWhereItWas() {
        var history = settledAtZero()
        history.arrive(at: place(1), now: at(5))
        history.settle(now: at(6))
        history.arrive(at: place(2), now: at(10))
        XCTAssertEqual(history.flipTarget, place(1), "still at 1 until 2 has had its second")
    }

    func testForgettingASessionDropsItsPlaces() {
        var history = settledAtZero()
        history.arrive(at: place(1, session: "api"), now: at(5))
        history.settle(now: at(6))
        history.arrive(at: place(2), now: at(10))
        history.settle(now: at(11))
        history.forget { $0.sessionName == "api" }
        XCTAssertEqual(history.places, [place(0)])
        XCTAssertEqual(history.current, place(2))
    }

    func testForgettingTheCurrentPlaceLeavesNoneCurrent() {
        var history = settledAtZero()
        history.arrive(at: place(1, session: "api"), now: at(5))
        history.forget { $0.sessionName == "api" }
        history.settle(now: at(9))
        XCTAssertEqual(history.current, place(0), "the pending arrival went with its session")
        history.forget { $0.sessionName == "main" }
        XCTAssertNil(history.current)
        XCTAssertEqual(history.places, [])
    }

    func testItSavesOnlyIDsAndComesBackTheSame() throws {
        var history = settledAtZero()
        history.arrive(at: place(1), now: at(5))
        history.settle(now: at(6))
        history.arrive(at: place(2), now: at(10))
        let data = try JSONEncoder().encode(history)
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(keys.keys), ["current", "places"], "a pending arrival is not kept")
        let back = try JSONDecoder().decode(TmuxPlaceHistory.self, from: data)
        XCTAssertEqual(back.current, place(1))
        XCTAssertEqual(back.places, [place(0)])
        XCTAssertNil(back.pending)
    }
}
