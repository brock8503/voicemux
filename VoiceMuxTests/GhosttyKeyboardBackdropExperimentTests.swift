import XCTest
@testable import VoiceMux

final class GhosttyKeyboardBackdropExperimentTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suiteName = "GhosttyKeyboardBackdropExperimentTests"

    override func setUp() {
        super.setUp()
        UserDefaults().removePersistentDomain(forName: suiteName)
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    func testTheExperimentIsOffUntilTurnedOnAndStaysAsSet() {
        XCTAssertFalse(GhosttyKeyboardBackdropExperiment.isOn(in: defaults))

        GhosttyKeyboardBackdropExperiment.set(true, in: defaults)
        XCTAssertTrue(GhosttyKeyboardBackdropExperiment.isOn(in: defaults))
        XCTAssertTrue(defaults.bool(forKey: GhosttyKeyboardBackdropExperiment.defaultsKey))

        GhosttyKeyboardBackdropExperiment.set(false, in: defaults)
        XCTAssertFalse(GhosttyKeyboardBackdropExperiment.isOn(in: defaults))
    }

    func testTheCoverIsTheKeyboardsOverlapOnlyWhileOnAndInFront() {
        let cover = GhosttyKeyboardBackdropExperiment.coverHeight
        XCTAssertEqual(cover(true, true, 336), 336)
        XCTAssertEqual(cover(false, true, 336), 0, "off")
        XCTAssertEqual(cover(true, false, 336), 0, "another screen in front")
        XCTAssertEqual(cover(true, true, 0), 0, "no keyboard")
        XCTAssertEqual(cover(true, true, -4), 0)
        XCTAssertEqual(cover(true, true, .infinity), 0)
    }
}
