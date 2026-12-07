import UIKit
import XCTest
@testable import VoiceMux

/// The bundled monospaced face behind every VoiceMux UI font.
final class VoiceMuxFontTests: XCTestCase {
    @MainActor
    func testTypedInputUsesTheTerminalsFaceAndSize() {
        defer { VoiceMuxFontScale.shared.update(terminalFontSize: nil) }
        VoiceMuxFontScale.shared.update(terminalFontSize: 12)
        let font = VoiceMuxFont.uiTerminalInput
        XCTAssertEqual(font.fontName, "JetBrainsMono-Regular")
        XCTAssertEqual(font.pointSize, 12 * VoiceMuxFontScale.uiPointsPerTerminalPoint, accuracy: 0.01)
    }

    func testAllFacesRegistered() {
        for name in VoiceMuxFont.faceNames {
            XCTAssertNotNil(UIFont(name: name, size: 12), "\(name) is not registered")
        }
    }

    func testBodyUsesRegularFace() {
        XCTAssertEqual(VoiceMuxFont.uiFont(.body).fontName, "JetBrainsMono-Regular")
    }

    func testBoldWeightResolvesToBoldFace() {
        XCTAssertEqual(VoiceMuxFont.uiFont(.body, weight: .bold).fontName, "JetBrainsMono-Bold")
    }

    func testSemiboldWeightResolvesToSemiBoldFace() {
        XCTAssertEqual(VoiceMuxFont.uiFont(.headline, weight: .semibold).fontName, "JetBrainsMono-SemiBold")
    }

    /// With no terminal size to follow (the host app may have set one), fonts scale with Dynamic Type.
    @MainActor
    func testUIFontScalesWithContentSize() {
        VoiceMuxFontScale.shared.update(terminalFontSize: nil)
        let large = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraLarge)
        let regular = VoiceMuxFont.uiFont(.body).pointSize
        let scaled = VoiceMuxFont.uiFont(.body, compatibleWith: large).pointSize
        XCTAssertGreaterThan(scaled, regular)
    }

    @MainActor
    func testAppearanceSetsNavigationTitleFont() {
        VoiceMuxFontAppearance.apply()
        let attrs = UINavigationBar.appearance().standardAppearance.titleTextAttributes
        XCTAssertEqual((attrs[.font] as? UIFont)?.familyName, "JetBrains Mono")
        let large = UINavigationBar.appearance().standardAppearance.largeTitleTextAttributes
        XCTAssertEqual((large[.font] as? UIFont)?.familyName, "JetBrains Mono")
    }

    @MainActor
    func testAppearanceSetsSemiBoldDoneButtonFont() {
        VoiceMuxFontAppearance.apply()
        let done = UINavigationBar.appearance().scrollEdgeAppearance?.doneButtonAppearance.normal.titleTextAttributes
        XCTAssertEqual((done?[.font] as? UIFont)?.fontName, "JetBrainsMono-SemiBold")
    }

    override func tearDown() async throws {
        await VoiceMuxFont.setChoice(nil)
        try await super.tearDown()
    }

    @MainActor
    func testSingleFaceFontMapsEveryWeightToItsFace() throws {
        let store = CustomFontStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true))
        let fixture = try XCTUnwrap(Bundle(for: VoiceMuxFontTests.self).url(forResource: "TestImport", withExtension: "ttf"))
        let imported = try store.importFont(from: fixture)
        VoiceMuxFont.setChoice(imported)
        XCTAssertEqual(VoiceMuxFont.faceName(for: .regular), imported.postScriptName)
        XCTAssertEqual(VoiceMuxFont.faceName(for: .bold), imported.postScriptName)
        XCTAssertEqual(VoiceMuxFont.faceName(for: .semibold), imported.postScriptName)
    }

    @MainActor
    func testMissingImportedFontFallsBackToJetBrainsMono() {
        VoiceMuxFont.setChoice(TerminalFontChoice(postScriptName: "NoSuchFont-Semibold", familyName: "No Such", fileName: "gone.otf"))
        XCTAssertEqual(VoiceMuxFont.faceName(for: .bold), "JetBrainsMono-Bold")
        XCTAssertEqual(VoiceMuxFont.uiFont(.body).fontName, "JetBrainsMono-Regular")
    }

    /// Intended (user decision, 2026-12-07): the navigation bar's titles stop at the system's extra large size, so
    /// at the accessibility sizes they don't truncate between the bar's buttons, while body text goes on growing.
    /// Not a bug to make them scale.
    @MainActor
    func testNavTitlesStopGrowingAtExtraLarge() {
        VoiceMuxFontScale.shared.update(terminalFontSize: nil)
        let largest = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        let extraLarge = UIFont.preferredFont(
            forTextStyle: .headline,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .extraLarge)
        ).pointSize
        let title = VoiceMuxFontAppearance.barFont(.headline, weight: .semibold, compatibleWith: largest)
        XCTAssertEqual(title.pointSize, extraLarge, accuracy: 0.01)
        XCTAssertEqual(title.fontName, "JetBrainsMono-SemiBold")
        XCTAssertGreaterThan(VoiceMuxFont.uiFont(.headline, compatibleWith: largest).pointSize, extraLarge)

        let regular = UITraitCollection(preferredContentSizeCategory: .large)
        XCTAssertEqual(
            VoiceMuxFontAppearance.barFont(.headline, compatibleWith: regular).pointSize,
            VoiceMuxFont.uiFont(.headline, compatibleWith: regular).pointSize
        )
        // The bars draw their titles in it.
        VoiceMuxFontAppearance.apply()
        let barTitle = UINavigationBar.appearance().standardAppearance.titleTextAttributes[.font] as? UIFont
        XCTAssertEqual(barTitle, VoiceMuxFontAppearance.barFont(.headline, weight: .semibold))
    }
}
