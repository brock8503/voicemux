import UIKit
import XCTest
@testable import VoiceMux

/// Settings' Speech Model row and the list it opens at AX5 (was ComposerSpeechModelUITests).
@MainActor
final class ComposerSpeechModelLargeTextAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testTheRowAndListReadAtTheLargestTextSize() throws {
        AppHarness.launch(AppHarness.seededServerEnvironment, contentSize: .accessibilityExtraExtraExtraLarge)
        XCTAssertTrue(TouchDriver.tap("library.session.resume", timeout: 15))
        Sched2.button("terminal.toolbar-key.0", timeout: 15)
        tapButton("terminal.navigation")
        for _ in 0..<6 {
            guard AXDriver.waitForSettled("terminal.navigation.back", timeout: 1) != nil else { break }
            tapButton("terminal.navigation.back")
        }
        tapButton("terminal.navigation.settings")
        let key = "settings.speechModel"
        Sched2.reachInSettings(key)
        let row = try XCTUnwrap(AXDriver.waitForSettled(key, timeout: 3))
        XCTAssertTrue(row.accessibilityTraits.contains(.button))
        XCTAssertTrue(AXDriver.isHittable(row))
        AppHarness.attachScreenshot("settings row AX5", to: self)
        // Even the shortest selection needs a title and a wrapping subtitle at AX5.
        XCTAssertGreaterThan(row.accessibilityFrame.height, 90, "Speech Model row: \(row.accessibilityFrame)")
        XCTAssertTrue(TouchDriver.tap(key))

        let words = try XCTUnwrap(AXDriver.waitForSettled("settings.speechModel.appleWithWords", timeout: 3))
        XCTAssertTrue(words.accessibilityTraits.contains(.button))
        AppHarness.attachScreenshot("list AX5", to: self)
        // The title and its long explanation need more than one line each. The accessibility label alone
        // still contains all the words when SwiftUI cuts the visible lines.
        let frame = words.accessibilityFrame
        XCTAssertGreaterThan(frame.height, 160, "Apple with terminal words: \(frame)")
    }

    private func tapButton(_ key: String) {
        Sched2.button(key, timeout: 5)
        XCTAssertTrue(TouchDriver.tap(key))
    }
}
