import UIKit
import XCTest
@testable import VoiceMux

/// An unreachable server on the local network may be blocked by a refused Local Network permission: its notice says
/// so and opens Settings in place of Edit Server; a server elsewhere isn't told that (was NoticeUITests'
/// testAnUnreachableLocalServerPointsAtLocalNetworkInSettings).
@MainActor
final class NoticeLocalNetworkAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testAnUnreachableLocalServerPointsAtLocalNetworkInSettings() {
        let cases = [("192.168.1.20", "dracula"), ("192.168.1.20", "voicemuxLight"), ("example.com", "dracula")]
        for (host, theme) in cases {
            let isLocal = host != "example.com"
            var environment = AppHarness.seededServerEnvironment
            environment["VOICEMUX_UI_TEST_THEME"] = theme
            environment["VOICEMUX_DEBUG_SERVER_HOST"] = host
            environment["VOICEMUX_UI_TEST_SERVER_FAILURE"] = "unreachable"
            AppHarness.launch(environment)
            XCTAssertTrue(TouchDriver.tap("library.server.row", timeout: 5), "no server row for \(host)")

            guard let retry = AXDriver.waitForSettled("library.server.retry", timeout: 5) else {
                XCTFail("no notice for \(host)")
                continue
            }
            XCTAssertTrue(retry.accessibilityTraits.contains(.button), "Try Again isn't a button, \(host)")
            let line = AXDriver.find("library.server.check-failed.line")?.accessibilityLabel ?? ""
            XCTAssertEqual(line.contains("Allow Local Network for VoiceMux in Settings"), isLocal, "\(host): \(line)")
            let settings = AXDriver.find("library.server.check-failed.settings")
            XCTAssertEqual(settings != nil, isLocal, "Open Settings, \(host)")
            XCTAssertEqual(settings?.accessibilityTraits.contains(.button) ?? isLocal, isLocal, "Open Settings type")
            let edit = AXDriver.find("library.server.check-failed.edit")
            XCTAssertEqual(edit != nil, !isLocal, "Edit Server, \(host)")
            XCTAssertEqual(edit?.accessibilityTraits.contains(.button) ?? !isLocal, !isLocal, "Edit Server type")
            if isLocal { AppHarness.attachScreenshot("server-unreachable-local-\(theme)", to: self) }
        }
    }
}
