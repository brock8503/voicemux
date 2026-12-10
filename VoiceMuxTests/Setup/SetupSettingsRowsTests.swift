import SwiftUI
@testable import VoiceMux
import XCTest

@MainActor
final class SetupSettingsRowsTests: XCTestCase {
    /// The row reads its step as it draws, so a badge follows the step's state ("not set up" until it is).
    func testAGroupRowReadsItsStepsBadgeLive() {
        let step = BadgedStep()
        let row = SetupGroupRow(focus: .voice, step: step) {}
        XCTAssertEqual(row.badge, "not set up")
        step.settingsBadge = nil
        XCTAssertNil(row.badge)
        XCTAssertEqual(row.title, "Set up voice…")
    }
}

@MainActor private final class BadgedStep: SetupStep {
    let id = SetupStepID.voice
    let title = "Voice"
    let settingsRowTitle = "Set up voice…"
    var settingsBadge: String? = "not set up"
    let canSkip = true
    func pageCount(in mode: SetupMode) -> Int { 1 }
    func page(at index: Int, in mode: SetupMode, actions: SetupPageActions) -> SetupPage {
        SetupPage(identifier: "p", content: AnyView(EmptyView()), primary: SetupButton(title: "Next") {})
    }
    func doneSummary() -> String { title }
}
