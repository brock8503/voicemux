import UIKit
import XCTest
@testable import VoiceMux

/// The unreachable seeded server and a second server added through the form show only their own status on Home.
@MainActor
final class MixedServersAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AppHarness.tearDown() }
    }

    func testAnUnreachableServerBesideOneThatAnswers() throws {
        var environment = AppHarness.seededServerEnvironment
        environment["VOICEMUX_UI_TEST_SERVER_FAILURE"] = "unreachable"
        environment["VOICEMUX_UI_TEST_SERVER_FAILURE_HOST"] = "example.com"
        AppHarness.launch(environment)
        XCTAssertNotNil(AXDriver.waitForSettled("library.add-server", timeout: 10))
        XCTAssertTrue(Sched2.hasTrait("library.add-server", .button))
        XCTAssertTrue(TouchDriver.tap("library.add-server"))
        let fields = [("connection.name", "Studio"), ("connection.host", "127.0.0.1"), ("connection.username", "demo"),
                      ("connection.password", "secret")]
        for (key, text) in fields {
            XCTAssertNotNil(AXDriver.waitForSettled(key, timeout: 3))
            guard Sched2.tapToFocus(key) else { return }
            let input = try XCTUnwrap(Sched2.textField(key))
            XCTAssertEqual(input.isSecureTextEntry, key == "connection.password", "wrong field kind for \(key)")
            XCTAssertNotNil(KeyboardDriver.waitForShown())
            input.insertText(text)
        }
        XCTAssertTrue(Sched2.hasTrait("connection.save", .button))
        XCTAssertTrue(TouchDriver.tap("connection.save"))
        XCTAssertTrue(AXDriver.waitForAbsence("connection.save", timeout: 10), "Studio wasn't added")
        AppHarness.waitForTransitions()
        if !Sched2.hasTrait("library.settings", .button) { tapBack() }

        let both = AppHarness.spin(timeout: 10) { self.rows.count >= 2 }
        XCTAssertTrue(both, "Home doesn't list both servers")
        let failing = try XCTUnwrap(row(named: "UI Test Server"))
        let answering = try XCTUnwrap(row(named: "Studio"))
        XCTAssertFalse(failing === answering, "both names matched one row")
        AppHarness.attachScreenshot("home-mixed", to: self)
        let said = AppHarness.spin(timeout: 10) {
            self.row(named: "UI Test Server").map { self.contains("Can’t Reach", in: $0) } == true
        }
        XCTAssertTrue(said, "UI Test Server doesn't say it can't be reached")
        let studio = try XCTUnwrap(row(named: "Studio"))
        XCTAssertFalse(contains("Can’t Reach", in: studio), "Studio says it can't be reached")
    }

    private var rows: [NSObject] { AXDriver.findAll { $0 == "library.server.row" } }

    private func row(named name: String) -> NSObject? {
        rows.first { contains(name, in: $0) }
    }

    /// As in XCUI, the combined label may include the text, or a static text inside the row may match exactly.
    private func contains(_ text: String, in row: NSObject) -> Bool {
        if row.accessibilityLabel?.contains(text) == true { return true }
        return AXDriver.elements(inside: row).contains {
            $0.accessibilityTraits.contains(.staticText) && $0.accessibilityLabel == text
        }
    }

    private func tapBack() {
        guard let window = AppHarness.root else { return XCTFail("no window") }
        func visibleBar(_ view: UIView) -> UINavigationBar? {
            guard !view.isHidden, view.alpha > 0 else { return nil }
            if let bar = view as? UINavigationBar, bar.backItem != nil { return bar }
            return view.subviews.lazy.compactMap { visibleBar($0) }.first
        }
        guard let bar = visibleBar(window), let back = AXDriver.elements(inside: bar).first(where: {
            $0.accessibilityTraits.contains(.button) && $0.accessibilityFrame.midX < bar.accessibilityFrame.midX
        }) else { return XCTFail("no leading Back button") }
        TouchDriver.tap(at: back.accessibilityActivationPoint)
        AppHarness.waitForTransitions()
    }
}
