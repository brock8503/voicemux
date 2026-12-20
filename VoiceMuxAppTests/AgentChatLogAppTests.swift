import UIKit
import XCTest
@testable import VoiceMux

/// Settings > Agent > Conversations, the seeded chat history by day, one opened as its transcript (was
/// AgentChatLogUITests' list test). Settings opens from Home's toolbar, by touch.
@MainActor
final class AgentChatLogAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AgentAppLaunch.tearDown() }
    }

    func testConversationsListsSavedChatsByDayAndOpensOneAsItsTranscript() {
        openConversations()
        guard let rename = row("Rename the build window") else { return XCTFail("no Rename row") }
        let renameLabel = rename.accessibilityLabel ?? ""
        XCTAssertTrue(renameLabel.contains("main > editor"), renameLabel)
        let cpu = row("What's using the CPU?")?.accessibilityLabel ?? ""
        XCTAssertTrue(cpu.hasSuffix("Home"), cpu)
        // A row can show twice in the tree (its button and the view under it), so count identifiers.
        var rowIDs = Set<String>()
        _ = AXDriver.findAll { id in
            if id.hasPrefix("agent.chatlog.row.") { rowIDs.insert(id) }
            return false
        }
        XCTAssertEqual(rowIDs.count, 3, "rows: \(rowIDs.sorted())")
        let labels = Set((AppHarness.root.map { AXDriver.labels(inside: $0) } ?? []).map { $0.uppercased() })
        XCTAssertTrue(labels.contains("TODAY") && labels.contains("YESTERDAY"), "no day headers")

        press(rename)
        guard let place = AXDriver.waitFor("agent.chatlog.place", timeout: 3) else {
            return XCTFail("the transcript didn't open")
        }
        XCTAssertEqual(place.accessibilityLabel, "main > editor")
        guard let asked = AXDriver.find("agent.bubble.seed-today-0"),
              let answered = AXDriver.find("agent.bubble.seed-today-3") else {
            return XCTFail("the bubbles are missing")
        }
        XCTAssertGreaterThan(center(asked).x, center(answered).x, "the user's bubble should be on the right")
        guard let ran = AXDriver.find("agent.chatlog.tool.seed-today-1"),
              let failed = AXDriver.find("agent.chatlog.tool.seed-today-2") else {
            return XCTFail("the tool chips are missing")
        }
        let ranLabel = ran.accessibilityLabel ?? "", failedLabel = failed.accessibilityLabel ?? ""
        XCTAssertFalse(ranLabel.contains("Failed"), ranLabel)
        XCTAssertTrue(failedLabel.hasSuffix("Failed"), "a failed step says so to VoiceOver: \(failedLabel)")
        XCTAssertTrue(failedLabel.contains("pane %3"), failedLabel)
    }

    private func openConversations() {
        AgentAppLaunch.launch(
            script: "live-on-start", opensTerminal: false, environment: ["VOICEMUX_UI_TEST_CHAT_LOG": "seed"]
        )
        XCTAssertNotNil(AXDriver.waitForSettled("library.settings", timeout: 5), "no Settings button")
        XCTAssertTrue(TouchDriver.tap("library.settings"))
        XCTAssertNotNil(AXDriver.waitFor("settings.form", timeout: 5), "Settings didn't open")
        guard let conversations = scrollSettings(to: "agent.settings.conversations") else {
            return XCTFail("Settings has no Conversations row")
        }
        press(conversations)
        XCTAssertNotNil(AXDriver.waitFor("agent.chatlog.saving", timeout: 3), "Conversations didn't open")
        let listed = AppHarness.spin(timeout: 3) { AXDriver.find { $0.hasPrefix("agent.chatlog.row.") } != nil }
        XCTAssertTrue(listed, "no rows")
    }

    /// Activates `element`, or taps it where activation can't reach it.
    private func press(_ element: NSObject) {
        if !element.accessibilityActivate() { TouchDriver.tap(at: center(element)) }
    }

    private func row(_ firstLine: String) -> NSObject? {
        AXDriver.findAll { $0.hasPrefix("agent.chatlog.row.") }
            .first { $0.accessibilityLabel?.hasPrefix(firstLine) == true }
    }

    private func center(_ element: NSObject) -> CGPoint {
        CGPoint(x: element.accessibilityFrame.midX, y: element.accessibilityFrame.midY)
    }

    /// Drags Settings' form up until `key`'s row is made and wholly on screen.
    private func scrollSettings(to key: String, maxDrags: Int = 60) -> NSObject? {
        guard let window = AppHarness.root else { return nil }
        let bounds = window.bounds
        for _ in 0..<maxDrags {
            if let row = AXDriver.find(key), bounds.insetBy(dx: 0, dy: 34).contains(row.accessibilityFrame) {
                return row
            }
            TouchDriver.drag(
                from: CGPoint(x: bounds.minX + 12, y: bounds.maxY * 0.8),
                to: CGPoint(x: bounds.minX + 12, y: bounds.maxY * 0.3)
            )
            AppHarness.spin(timeout: 0.3)
        }
        return AXDriver.find(key)
    }
}
