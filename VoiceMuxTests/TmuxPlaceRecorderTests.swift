import Combine
import XCTest
@testable import VoiceMux

/// The recorder settles arrivals after their dwell, saves only what History keeps, and reads places from tmux.
@MainActor
final class TmuxPlaceRecorderTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "TmuxPlaceRecorderTests"
    private let server = UUID()
    private var clock = Date(timeIntervalSinceReferenceDate: 0)

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func recorder() -> TmuxPlaceRecorder {
        TmuxPlaceRecorder(store: TmuxPlaceHistoryStore(defaults: defaults)) { [unowned self] in clock }
    }

    private func place(_ window: String, _ pane: String) -> TmuxPlace {
        TmuxPlace(serverID: server, sessionName: "main", windowID: window, paneID: pane)
    }

    func testAnArrivalSettlesOnItsOwnAfterTheDwell() async throws {
        let recorder = TmuxPlaceRecorder(store: nil)
        recorder.arrive(at: place("@1", "%1"))
        XCTAssertNil(recorder.history.current)
        try await Task.sleep(for: .seconds(TmuxPlaceHistory.dwell + 0.5))
        XCTAssertEqual(recorder.history.current, place("@1", "%1"))
    }

    func testASettledArrivalIsSavedAndLoadsBack() {
        let first = recorder()
        first.arrive(at: place("@1", "%1"))
        clock += 2
        first.settle()
        first.arrive(at: place("@2", "%3"))
        clock += 2
        first.settle()
        XCTAssertEqual(recorder().history.places, [place("@1", "%1")])
        XCTAssertEqual(recorder().history.current, place("@2", "%3"))
    }

    /// The workspace shell observes the recorder, and the root reports the screen often.
    func testArrivingAgainWhereItIsPublishesNothing() {
        let recorder = recorder()
        var sends = 0
        let watch = recorder.objectWillChange.sink { sends += 1 }
        recorder.arrive(at: place("@1", "%1"))
        recorder.arrive(at: place("@1", "%1"))
        XCTAssertEqual(sends, 1, "a repeat of the pending arrival published")
        clock += 2
        recorder.settle()
        recorder.arrive(at: place("@1", "%1"))
        recorder.label(["key": .init(name: "logs", index: 1)])
        XCTAssertEqual(sends, 2, "a repeat of the settled place published")
        watch.cancel()
    }

    func testAnArrivalNotYetSettledIsNotSaved() {
        let first = recorder()
        first.arrive(at: place("@1", "%1"))
        XCTAssertNil(defaults.data(forKey: TmuxPlaceHistoryStore.key))
    }

    func testForgettingDropsAndSaves() {
        let first = recorder()
        first.arrive(at: place("@1", "%1"))
        clock += 2
        first.settle()
        first.forget { $0.windowID == "@1" }
        XCTAssertNil(recorder().history.current)
    }

    func testThePlaceOfATopologyIsItsActiveWindowsActivePane() {
        let topology = TmuxPlaceNavigationTests.topology()
        XCTAssertEqual(TmuxPlace(serverID: server, topology: topology), place("@2", "%3"))
    }

    func testATopologyWithNoActiveWindowHasNoPlace() {
        let topology = TmuxSessionController.TopologySnapshot(
            sessionName: "main", windows: [], panes: [], activeWindowID: nil
        )
        XCTAssertNil(TmuxPlace(serverID: server, topology: topology))
    }

    func testLabelsTakeEachWindowsNameAndAnyPanesNumber() {
        let labels = TmuxPlace.labels(
            serverID: server,
            topology: TmuxPlaceNavigationTests.topology(),
            paneIndexes: [2: TmuxPaneIndex(window: 4, pane: 1)]
        )
        XCTAssertEqual(labels[place("@1", "%1").windowKey], TmuxPlaceRecorder.Label(name: "logs", index: 4))
        XCTAssertEqual(labels[place("@2", "%3").windowKey], TmuxPlaceRecorder.Label(name: "build", index: nil))
    }

    func testIDsReadBackFromTheirTmuxForms() {
        XCTAssertEqual(TmuxPlace.tmuxPaneID("%12"), TmuxPaneID(12))
        XCTAssertEqual(TmuxPlace.tmuxWindowID("@3"), TmuxWindowID(3))
        XCTAssertNil(TmuxPlace.tmuxPaneID("12"))
        XCTAssertNil(TmuxPlace.tmuxWindowID("%3"))
    }
}
