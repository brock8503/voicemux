import SwiftUI
import XCTest
@testable import VoiceMux

/// Every row that opens something ends in one chevron (the controls audit's P7): Home's server and session rows,
/// Settings' Set Up rows and the shortcut rows draw the same glyph, size and ink.
final class RowChevronTests: XCTestCase {
    func testTheChevronIsBodySemiboldSmallInTheSectionInk() {
        XCTAssertEqual(RowChevron.systemName, "chevron.forward")
        XCTAssertEqual(RowChevron.font, .system(.body, weight: .semibold))
        XCTAssertEqual(RowChevron.scale, .small)
        XCTAssertEqual(RowChevron.ink.role, .sectionHeader)
    }
}
