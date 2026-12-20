import UIKit
import XCTest

/// Ways to screens the in-process tests share.
@MainActor
extension AppHarness {
    /// Settings over the terminal from the navigation menu's Servers level, as the UI tests' openSettingsFromTerminal
    /// does: the navigation button, Back until there is none, then the Servers level's gear (a plain button, unlike
    /// Home's toolbar gear).
    static func openSettingsFromTerminal(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(AXDriver.tap("terminal.navigation", timeout: 5), file: file, line: line)
        for _ in 0..<6 where AXDriver.waitFor("terminal.navigation.back", timeout: 1) != nil {
            AXDriver.tap("terminal.navigation.back")
        }
        XCTAssertTrue(AXDriver.tap("terminal.navigation.settings", timeout: 2), "no Settings on the servers",
                      file: file, line: line)
        XCTAssertNotNil(AXDriver.waitFor("settings.form", timeout: 5), "Settings didn't open", file: file, line: line)
    }
}
