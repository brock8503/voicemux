import UIKit
import XCTest
@testable import VoiceMux

/// iOS's Bold Text setting draws VoiceMux's own UI text a face heavier, as it does the system's; typed input keeps
/// the terminal's face.
final class VoiceMuxFontBoldTextTests: XCTestCase {
    @MainActor
    func testBoldTextDrawsEachWeightAFaceHeavier() {
        defer { VoiceMuxFontScale.shared.update(boldText: false) }
        VoiceMuxFontScale.shared.update(boldText: true)
        XCTAssertEqual(VoiceMuxFont.uiFont(.body).fontName, "JetBrainsMono-SemiBold")
        XCTAssertEqual(VoiceMuxFont.uiFont(.body, weight: .medium).fontName, "JetBrainsMono-Bold")
        XCTAssertEqual(VoiceMuxFont.uiFont(.body, weight: .semibold).fontName, "JetBrainsMono-Bold")
        XCTAssertEqual(VoiceMuxFont.uiFont(.body, weight: .bold).fontName, "JetBrainsMono-Bold")
        XCTAssertEqual(VoiceMuxFont.uiFixed(12).fontName, "JetBrainsMono-SemiBold")
    }

    @MainActor
    func testWithoutBoldTextEachWeightKeepsItsFace() {
        VoiceMuxFontScale.shared.update(boldText: false)
        XCTAssertEqual(VoiceMuxFont.uiFont(.body).fontName, "JetBrainsMono-Regular")
        XCTAssertEqual(VoiceMuxFont.uiFont(.body, weight: .medium).fontName, "JetBrainsMono-Medium")
    }

    @MainActor
    func testTypedInputKeepsTheTerminalsFaceWithBoldText() {
        defer { VoiceMuxFontScale.shared.update(boldText: false) }
        VoiceMuxFontScale.shared.update(boldText: true)
        XCTAssertEqual(VoiceMuxFont.uiTerminalInput.fontName, "JetBrainsMono-Regular")
    }

    @MainActor
    func testAnImportedFaceIsUsedAsItIsWithBoldText() throws {
        let face = try XCTUnwrap(VoiceMuxFont.faceNames.first { $0 == "JetBrainsMono-Medium" })
        defer {
            VoiceMuxFontScale.shared.update(boldText: false)
            VoiceMuxFontScale.shared.update(customFace: nil)
        }
        VoiceMuxFontScale.shared.update(customFace: face)
        VoiceMuxFontScale.shared.update(boldText: true)
        XCTAssertEqual(VoiceMuxFont.uiFont(.body).fontName, face)
    }
}
