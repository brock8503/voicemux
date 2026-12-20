import UIKit
import XCTest
@testable import VoiceMux

/// Home's own controls, read without leaving it.
@MainActor
final class HomeAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    /// The gear is an icon only: VoiceOver says "Settings" (was part of VoiceMuxAppUITests'
    /// testToolbarKeysUpdateRetainedSimulatorTerminalAndFirstSlotOpensShortcuts).
    func testTheSettingsButtonIsNamedSettings() {
        AppHarness.launch(AppHarness.seededServerEnvironment)
        guard let gear = AXDriver.waitFor("library.settings", timeout: 5) else { return XCTFail("no Settings button") }
        let label = gear.accessibilityLabel ?? AXDriver.labels(inside: gear).first
        XCTAssertEqual(label, "Settings")
    }

    /// The driver's predicate queries meet Home's elements by an identifier's prefix.
    func testTheDriverFindsElementsByAnIdentifierPrefix() {
        AppHarness.launch(AppHarness.seededServerEnvironment)
        XCTAssertNotNil(AXDriver.waitFor("library.settings", timeout: 5))
        XCTAssertNotNil(AXDriver.find { $0.hasPrefix("library.sett") }, "no element by prefix")
        let library = AXDriver.findAll { $0.hasPrefix("library.") }
        XCTAssertGreaterThan(library.count, 1, "only \(library.count) library elements")
        XCTAssertNil(AXDriver.find { $0.hasPrefix("no.such.prefix.") })
    }
}
