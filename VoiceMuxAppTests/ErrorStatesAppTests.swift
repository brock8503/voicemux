import UIKit
import XCTest
@testable import VoiceMux

/// Each empty and error state says what is wrong in a line, with the one action that fixes it, in a dark and a light
/// theme, each photographed (was ErrorStatesUITests' screen tests).
@MainActor
final class ErrorStatesAppTests: XCTestCase {
    private static let themes = ["dracula", "voicemuxLight"]

    override func setUp() async throws {
        // Every state is checked and photographed even when one before it fails.
        continueAfterFailure = true
    }

    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testNoServers() {
        for theme in Self.themes {
            AppHarness.launch(["VOICEMUX_UI_TEST_THEME": theme])
            XCTAssertNotNil(AXDriver.waitFor("library.empty.add-server", timeout: 5), "\(theme): no Add Server")
            AppHarness.attachScreenshot("no-servers-\(theme)", to: self)
        }
    }

    /// The server page's Notice title for each failure, in the words the terminal's panel uses (`ErrorCopy`).
    private static let serverPageWords = [
        "unreachable": "Can’t reach the server",
        "authentication": "Sign-in refused",
        "tmuxMissing": "tmux isn’t on the server"
    ]

    func testServerPageStates() {
        let actions = [
            "unreachable": "library.server.retry",
            "authentication": "library.server.update-credentials",
            "noSessions": "library.server.new-session.empty",
            "tmuxMissing": "library.server.set-paths"
        ]
        for (failure, action) in actions.sorted(by: { $0.key < $1.key }) {
            for theme in Self.themes {
                launchSeeded(failure: failure, theme: theme)
                openFirstServer()
                XCTAssertNotNil(AXDriver.waitFor(action, timeout: 5), "\(failure): no \(action)")
                if let words = Self.serverPageWords[failure] {
                    XCTAssertNotNil(AXDriver.find(words), "\(failure): the server page doesn't say \(words)")
                }
                AppHarness.attachScreenshot("server-\(failure)-\(theme)", to: self)
            }
        }
    }

    /// A notice's actions are 44 points tall to the touch and to VoiceOver, not just their text's height: the
    /// accessibility audit found Update Credentials too small to hit.
    func testANoticesActionsAreTallEnoughToHit() {
        launchSeeded(failure: "authentication", theme: "dracula")
        openFirstServer()
        guard let action = AXDriver.waitFor("library.server.update-credentials", timeout: 5) else {
            return XCTFail("no Update Credentials")
        }
        let height = action.accessibilityFrame.height
        XCTAssertGreaterThanOrEqual(height, 44, "Update Credentials is \(height) pt tall")
    }

    /// Taller hit areas mustn't reach into a neighbouring action, side by side or stacked at the largest text,
    /// where the 44-point frames abut.
    func testANoticesActionsDoNotOverlap() {
        for size in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            launchSeeded(failure: "unreachable", theme: "dracula", contentSize: size)
            openFirstServer()
            guard let retry = AXDriver.waitFor("library.server.retry", timeout: 5),
                  let edit = AXDriver.waitFor("library.server.check-failed.edit", timeout: 5) else {
                XCTFail("no actions at \(size.rawValue)")
                continue
            }
            let overlap = retry.accessibilityFrame.intersection(edit.accessibilityFrame)
            let touching = overlap.isNull || overlap.width * overlap.height == 0
            XCTAssertTrue(touching, "overlap \(overlap) at \(size.rawValue)")
            XCTAssertGreaterThanOrEqual(edit.accessibilityFrame.height, 44, "Edit Server at \(size.rawValue)")
            AppHarness.attachScreenshot("notice-actions-\(size.rawValue)", to: self)
        }
    }

    func testTerminalStates() {
        // By title: the panel's own identifier covers its buttons'.
        let actions = [
            "unreachable": "Try Again",
            "authentication": "Update Credentials",
            "sessionEnded": "Close",
            "tmuxMissing": "Try Again"
        ]
        for (failure, action) in actions.sorted(by: { $0.key < $1.key }) {
            for theme in Self.themes {
                launchSeeded(failure: failure, theme: theme)
                XCTAssertTrue(AXDriver.tap("library.session.resume", timeout: 5), "\(failure): no saved session")
                XCTAssertNotNil(AXDriver.waitFor("terminal.status.failed", timeout: 10), "\(failure): no repair panel")
                XCTAssertNotNil(AXDriver.find(action), "\(failure): no \(action)")
                AppHarness.attachScreenshot("terminal-\(failure)-\(theme)", to: self)
            }
        }
    }

    private func launchSeeded(failure: String, theme: String, contentSize: UIContentSizeCategory? = nil) {
        var environment = AppHarness.seededServerEnvironment
        environment["VOICEMUX_UI_TEST_THEME"] = theme
        if failure == "tmuxMissing" {
            environment["VOICEMUX_UI_TEST_TMUX_MISSING"] = "1"
        } else {
            environment["VOICEMUX_UI_TEST_SERVER_FAILURE"] = failure
        }
        AppHarness.launch(environment, contentSize: contentSize)
    }

    private func openFirstServer() {
        XCTAssertTrue(AXDriver.tap("library.server.row", timeout: 5), "no server row")
    }
}
