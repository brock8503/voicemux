import XCTest
@testable import VoiceMux

/// History's places outlast a relaunch, and a store that can't be read starts over.
final class TmuxPlaceHistoryStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "TmuxPlaceHistoryStoreTests"

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testNothingKeptLoadsEmpty() {
        XCTAssertEqual(TmuxPlaceHistoryStore(defaults: defaults).load(), TmuxPlaceHistory())
    }

    func testASavedHistoryLoadsBack() {
        let server = UUID()
        var history = TmuxPlaceHistory()
        for (offset, window) in ["@0", "@1"].enumerated() {
            let place = TmuxPlace(serverID: server, sessionName: "main", windowID: window, paneID: "%\(offset)")
            history.arrive(at: place, now: Date(timeIntervalSinceReferenceDate: Double(offset) * 10))
            history.settle(now: Date(timeIntervalSinceReferenceDate: Double(offset) * 10 + 1))
        }
        TmuxPlaceHistoryStore(defaults: defaults).save(history)
        let loaded = TmuxPlaceHistoryStore(defaults: defaults).load()
        XCTAssertEqual(loaded, history)
        XCTAssertEqual(loaded.flipTarget?.windowID, "@0")
    }

    func testUnreadableDataLoadsEmpty() {
        defaults.set(Data("not json".utf8), forKey: TmuxPlaceHistoryStore.key)
        XCTAssertEqual(TmuxPlaceHistoryStore(defaults: defaults).load(), TmuxPlaceHistory())
    }

    func testUnitTestsHaveNoAppStore() {
        XCTAssertNil(TmuxPlaceHistoryStore.app)
    }
}
