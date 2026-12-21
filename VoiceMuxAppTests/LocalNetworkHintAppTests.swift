import UIKit
import XCTest
@testable import VoiceMux

/// A server on the home network that doesn't answer may be one iOS isn't allowed to reach: the terminal's repair panel
/// says to allow Local Network and opens Settings. A server elsewhere reads as before. The failure is forced. Each
/// state's screenshot is attached. (LocalNetworkHintUITests, moved in process.)
@MainActor
final class LocalNetworkHintAppTests: XCTestCase {
    private static let hint = "Allow Local Network for VoiceMux in Settings"

    override func setUp() async throws {
        continueAfterFailure = true
    }

    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testTheTerminalPanelForAnUnreachableHomeServerOpensSettings() {
        let cases = [
            Case(host: "192.168.1.20", theme: "dracula", size: .large, tag: "local-dark"),
            Case(host: "192.168.1.20", theme: "voicemuxLight", size: .large, tag: "local-light"),
            Case(host: "studio.local", theme: "dracula", size: .accessibilityExtraExtraExtraLarge, tag: "local-ax"),
            Case(host: "example.com", theme: "dracula", size: .large, tag: "public-dark")
        ]
        for item in cases {
            // Each case ends its launch, as a relaunch ends the process: no failed session's retries run on into the
            // next case or the suite.
            defer { AppHarness.tearDown() }
            let (host, theme, size, tag) = (item.host, item.theme, item.size, item.tag)
            let isLocal = host != "example.com"
            var environment = AppHarness.seededServerEnvironment
            environment["VOICEMUX_UI_TEST_THEME"] = theme
            environment["VOICEMUX_DEBUG_SERVER_HOST"] = host
            environment["VOICEMUX_UI_TEST_SERVER_FAILURE"] = "unreachable"
            AppHarness.launch(environment, contentSize: size)
            XCTAssertNotNil(AXDriver.waitForSettled("library.session.resume", timeout: 15), "\(tag): no saved session")
            XCTAssertTrue(TouchDriver.tap("library.session.resume"), "\(tag): no saved session to touch")
            guard AXDriver.waitFor("terminal.status.failed", timeout: 10) != nil else {
                XCTFail("\(tag): no repair panel")
                continue
            }
            AppHarness.spin(timeout: 0.6)
            AppHarness.attachScreenshot("localnet-panel-\(tag)", to: self)
            // The id is on the panel's card and its button row alike: every node with it, and what is inside them.
            let nodes = AXDriver.findAll { $0 == "terminal.status.failed" }
            let inside = nodes + nodes.flatMap(AXDriver.elements(inside:))
            let shown = inside.filter { $0.accessibilityTraits.contains(.staticText) }
                .compactMap(\.accessibilityLabel)
            XCTAssertFalse(shown.isEmpty, "\(tag): no failed-panel static text")
            XCTAssertEqual(shown.contains { $0.contains(Self.hint) }, isLocal, "\(tag): the panel said \(shown)")

            // The panel's identifier covers its buttons, so they are found by title inside it: Home's own unreachable
            // notice has an Open Settings and a Try Again too.
            let buttons = ["Try Again", "Edit Server", "Open Settings"].map { title in
                inside.first { $0.accessibilityLabel == title && $0.accessibilityTraits.contains(.button) }
            }
            XCTAssertEqual(buttons[2] != nil, isLocal, "\(tag): Open Settings")
            assertButtons(buttons, isLocal: isLocal, tag: tag)
        }
    }

    /// The panel's buttons are buttons, can be hit on the window, and don't overlap.
    private func assertButtons(_ buttons: [NSObject?], isLocal: Bool, tag: String) {
        XCTAssertNotNil(buttons[0], "\(tag): missing Try Again button")
        XCTAssertNotNil(buttons[1], "\(tag): missing Edit Server button")
        guard let window = AppHarness.root else { return XCTFail("\(tag): no window") }
        for case let button? in buttons.prefix(isLocal ? 3 : 2) {
            let frame = window.convert(button.accessibilityFrame, from: nil)
            XCTAssertTrue(AXDriver.isHittable(button), "\(tag): \(button.accessibilityLabel ?? "?") at \(frame)")
            XCTAssertTrue(window.bounds.contains(frame), "\(tag): \(button.accessibilityLabel ?? "?") at \(frame)")
        }
        let present = buttons.compactMap { $0 }
        for (index, button) in present.enumerated() {
            for other in present.dropFirst(index + 1) {
                let overlap = button.accessibilityFrame.intersection(other.accessibilityFrame)
                XCTAssertTrue(overlap.isNull || overlap.width * overlap.height == 0, "\(tag): overlap \(overlap)")
            }
        }
    }

    private struct Case {
        let host: String
        let theme: String
        let size: UIContentSizeCategory
        let tag: String
    }
}
