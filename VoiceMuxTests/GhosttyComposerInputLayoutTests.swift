import XCTest
@testable import VoiceMux

final class GhosttyComposerInputLayoutTests: XCTestCase {
    /// Outside dictation the leading controls, the + and the composer row, take what the microphone and Send
    /// leave of the bar's width, less the spacing before each.
    func testLeadingGetsRemainingWidth() {
        XCTAssertEqual(
            GhosttyComposerInputLayout.leadingWidth(barWidth: 390, dictationWidth: 42, sendWidth: 42, horizontalSpacing: 2),
            390 - 42 - 42 - 4
        )
    }

    /// A bar too narrow for its trailing buttons leaves the leading controls nothing, never a negative width.
    func testLeadingWidthIsNeverNegative() {
        XCTAssertEqual(
            GhosttyComposerInputLayout.leadingWidth(barWidth: 60, dictationWidth: 42, sendWidth: 42, horizontalSpacing: 2),
            0
        )
    }
}
