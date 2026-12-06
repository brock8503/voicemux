import Foundation
import UIKit
import XCTest

@testable import VoiceMux

final class TerminalPreviewDocumentTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TerminalPreviewDocumentTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func write(_ name: String, _ data: Data) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    func testSourceAndLogsAreText() throws {
        let swift = try write("MenuPicker.swift", Data("import SwiftUI\n\tlet x = 1\r\n".utf8))
        XCTAssertEqual(
            try TerminalPreviewFileContent.classify(swift),
            .text(TerminalPreviewText(text: "import SwiftUI\n\tlet x = 1\r\n", isTruncated: false))
        )
        // A log keeps its colour codes; they show as they are.
        let log = try write("build", Data("\u{1b}[31merror\u{1b}[0m: é ✓\n".utf8))
        guard case .text(let text) = try TerminalPreviewFileContent.classify(log) else {
            return XCTFail("a log with escapes is text")
        }
        XCTAssertEqual(text.text, "\u{1b}[31merror\u{1b}[0m: é ✓\n")
    }

    func testBinaryGoesToQuickLook() throws {
        let pdf = try write("report.pdf", Data([0x25, 0x50, 0x44, 0x46, 0x00, 0x01, 0xFF]))
        XCTAssertEqual(try TerminalPreviewFileContent.classify(pdf), .quickLook)
        let latin1 = try write("old.txt", Data([0x63, 0x61, 0x66, 0xE9, 0x0A]))
        XCTAssertEqual(try TerminalPreviewFileContent.classify(latin1), .quickLook)
    }

    func testLongTextIsCutAtALineBreak() throws {
        let line = String(repeating: "x", count: 99) + "\n"
        let url = try write("big.log", Data(String(repeating: line, count: 30).utf8))
        guard case .text(let text) = try TerminalPreviewFileContent.classify(url, textLimit: 1_050) else {
            return XCTFail("text")
        }
        XCTAssertTrue(text.isTruncated)
        XCTAssertEqual(text.text, String(repeating: line, count: 10))
    }

    func testACutInsideAMultibyteCharacterStaysText() throws {
        // "é" is two bytes; a limit landing between them must not turn the file into binary.
        let url = try write("notes.md", Data(("ab\n" + String(repeating: "é", count: 20) + "\n").utf8))
        guard case .text(let text) = try TerminalPreviewFileContent.classify(url, textLimit: 8) else {
            return XCTFail("text")
        }
        XCTAssertEqual(text.text, "ab\n")
        XCTAssertTrue(text.isTruncated)
    }

    func testPicturesAreImagesAndABrokenOneGoesToQuickLook() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 3))
        let png = renderer.pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 3))
        }
        XCTAssertEqual(try TerminalPreviewFileContent.classify(write("shot.PNG", png)), .image)
        let jpeg = renderer.jpegData(withCompressionQuality: 0.8) { _ in }
        XCTAssertEqual(try TerminalPreviewFileContent.classify(write("photo.jpeg", jpeg)), .image)
        XCTAssertEqual(
            try TerminalPreviewFileContent.classify(write("logo.svg", Data("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8))),
            .image
        )
        XCTAssertEqual(try TerminalPreviewFileContent.classify(write("broken.png", Data("not a png".utf8))), .quickLook)
    }

    func testTextPageNumbersLinesEscapesAndUsesTheTheme() {
        let style = TerminalPreviewPage.Style(theme: .dracula, fontSize: 13)
        let page = TerminalPreviewPage.text(
            TerminalPreviewText(text: "<b>&\"x\"</b>\r\nsecond\n", isTruncated: false),
            style: style
        )
        XCTAssertTrue(page.contains("<span class=n>1</span><span class=t>&lt;b&gt;&amp;&quot;x&quot;&lt;/b&gt;</span>"), page)
        XCTAssertTrue(page.contains("<span class=n>2</span><span class=t>second</span>"))
        XCTAssertFalse(page.contains("<span class=n>3</span>"), "a final line break starts no empty line")
        XCTAssertTrue(page.contains("background: #\(String(format: "%06x", TerminalTheme.dracula.drawerSurfaceHex))"))
        XCTAssertTrue(page.contains("color: #f8f8f2"))
        // 13 points of Ghostty's, drawn at 96 dpi: 17.33 on screen.
        XCTAssertTrue(page.contains("font: 17.33px/1.5 'VoiceMuxTerminal'"), page)
        XCTAssertFalse(page.contains("<script"))
        XCTAssertFalse(page.contains("class=cut"))
    }

    /// A wrapped line's rows continue under its text, past its own indent, not back at the line numbers.
    func testAWrappedLineHangsPastItsIndent() {
        let page = TerminalPreviewPage.text(
            TerminalPreviewText(text: "{\n    \"a\": 1\n\tx\n", isTruncated: false),
            style: TerminalPreviewPage.Style(theme: .dracula, fontSize: 12)
        )
        XCTAssertTrue(page.contains("<span class=n>1</span><span class=t>{</span>"), page)
        XCTAssertTrue(page.contains("<span class=n>2</span><span class=t style=\"--h:4ch\">"), page)
        XCTAssertTrue(page.contains("<span class=n>3</span><span class=t style=\"--h:4ch\">"), page)
        XCTAssertTrue(page.contains("padding-left: calc(var(--h, 0ch) + 2ch)"))
        XCTAssertTrue(page.contains("text-indent: calc(-1 * (var(--h, 0ch) + 2ch))"))
        XCTAssertEqual(TerminalPreviewPage.hangingIndent(of: "  \t  x"), 6)
    }

    /// The drawer is raised off the terminal: lighter in a dark theme, darker in a light one.
    func testTheDrawerSurfaceIsRaisedOffTheTerminal() {
        func luminance(_ hex: UInt32) -> Double {
            Double((hex >> 16) & 0xFF) * 0.2126 + Double((hex >> 8) & 0xFF) * 0.7152 + Double(hex & 0xFF) * 0.0722
        }
        for theme in [TerminalTheme.dracula, .voicemuxDark, .ghosttyDefault] {
            XCTAssertGreaterThan(luminance(theme.drawerSurfaceHex), luminance(theme.terminalBackgroundHex), "\(theme)")
        }
        XCTAssertLessThan(
            luminance(TerminalTheme.voicemuxLight.drawerSurfaceHex),
            luminance(TerminalTheme.voicemuxLight.terminalBackgroundHex)
        )
    }

    /// Line numbers are the theme's secondary text: readable against the background, quieter than the text.
    func testLineNumbersAreTheThemesSecondaryText() {
        for theme in [TerminalTheme.dracula, .voicemuxDark, .voicemuxLight] {
            let style = TerminalPreviewPage.Style(theme: theme, fontSize: 12)
            func color(_ hex: UInt32) -> GhosttyTerminalColors.Color {
                .init(red: UInt8((hex >> 16) & 0xFF), green: UInt8((hex >> 8) & 0xFF), blue: UInt8(hex & 0xFF))
            }
            let dim = color(style.dimHex), background = color(style.backgroundHex)
            XCTAssertGreaterThanOrEqual(GhosttyTerminalColors.contrast(dim, background), 4.5, "\(theme)")
            XCTAssertLessThan(
                GhosttyTerminalColors.contrast(dim, background),
                GhosttyTerminalColors.contrast(color(style.foregroundHex), background),
                "\(theme)"
            )
        }
    }

    /// The text is the terminal's size: the server's setting, else the device's rule, as the terminal on
    /// screen; Ghostty's built-in 12 only where that rule leaves it.
    @MainActor
    func testFontSizeFollowsTheTerminalsRule() {
        var settings = TerminalSettings.default
        settings.fontSize = 15
        XCTAssertEqual(TerminalPreviewPage.fontSize(for: settings), 15)
        settings.fontSize = nil
        XCTAssertEqual(
            TerminalPreviewPage.fontSize(for: settings),
            Double(GhosttyTerminalAppearancePolicy.currentDeviceFontSize(settings: settings) ?? 12)
        )
        XCTAssertEqual(TerminalPreviewPage.fontSize(terminalFontSize: nil), 12)
    }

    /// The page is in the terminal's face and size: an imported font, embedded from its file, at the size its
    /// settings give; the bundled face when none is set or the one set can't be drawn.
    @MainActor
    func testThePageCarriesTheTerminalsFaceAndSize() throws {
        let file = try XCTUnwrap(Bundle.main.url(forResource: "JetBrainsMono-Regular", withExtension: "ttf"))
        let face = TerminalPreviewPage.Style.Face(postScriptName: "ImportedMono-Regular", file: file)
        let page = TerminalPreviewPage.text(
            TerminalPreviewText(text: "let x = 1\n", isTruncated: false),
            style: TerminalPreviewPage.Style(theme: .dracula, fontSize: 17, font: face)
        )
        XCTAssertTrue(page.contains("@font-face { font-family: 'VoiceMuxTerminal-ImportedMono-Regular'; src: url(data:font/ttf;base64,"))
        XCTAssertTrue(page.contains("font: 22.67px/1.5 'VoiceMuxTerminal-ImportedMono-Regular'"))

        var settings = TerminalSettings.default
        settings.fontSize = 19
        let bundled = TerminalPreviewPage.Style(theme: .dracula, settings: settings)
        XCTAssertEqual(bundled.fontSize, 19)
        XCTAssertNil(bundled.font)
        // A font whose face isn't registered here can't be drawn, so the bundled one stands in.
        settings.font = TerminalFontChoice(postScriptName: "NoSuchFace-Regular", familyName: "No Such", fileName: "none.ttf")
        XCTAssertNil(TerminalPreviewPage.Style(theme: .dracula, settings: settings).font)
        // A face that is registered is the page's.
        settings.font = TerminalFontChoice(postScriptName: "Menlo-Regular", familyName: "Menlo", fileName: "menlo.ttf")
        XCTAssertEqual(TerminalPreviewPage.Style(theme: .dracula, settings: settings).font?.postScriptName, "Menlo-Regular")
    }

    /// A change to the terminal's size or face is a different style, so the open page is drawn again
    /// (`TerminalPreviewDocumentView` reloads on a new style).
    @MainActor
    func testChangingTheTerminalsFontMakesANewPage() {
        var settings = TerminalSettings.default
        settings.fontSize = 13
        let before = TerminalPreviewPage.Style(theme: .dracula, settings: settings)
        settings.fontSize = 16
        let after = TerminalPreviewPage.Style(theme: .dracula, settings: settings)
        XCTAssertNotEqual(before, after)
        let text = TerminalPreviewText(text: "x\n", isTruncated: false)
        XCTAssertTrue(TerminalPreviewPage.text(text, style: after).contains("font: 21.33px/1.5"))
        XCTAssertEqual(TerminalPreviewPage.cssFontSize(TerminalPreviewPage.Style(theme: .dracula, fontSize: 12)), "16")
        XCTAssertNotEqual(
            TerminalPreviewDocumentView.LoadKey(content: .text(text), style: before),
            TerminalPreviewDocumentView.LoadKey(content: .text(text), style: after)
        )
    }

    /// A long line wraps at the sheet's width at the terminal's size, never scrolling sideways.
    func testALongLineWraps() {
        let page = TerminalPreviewPage.text(
            TerminalPreviewText(text: String(repeating: "word ", count: 80) + "\n", isTruncated: false),
            style: TerminalPreviewPage.Style(theme: .dracula, fontSize: 18)
        )
        XCTAssertTrue(page.contains("white-space: pre-wrap; word-break: break-word; overflow-wrap: anywhere"))
        XCTAssertTrue(page.contains("width=device-width, initial-scale=1\""))
    }

    func testTruncatedTextSaysSo() {
        let page = TerminalPreviewPage.text(
            TerminalPreviewText(text: "a\nb\n", isTruncated: true),
            style: TerminalPreviewPage.Style(theme: .voicemuxLight, fontSize: 12)
        )
        XCTAssertTrue(page.contains("The file goes on: the preview shows its first 2 lines."), page)
    }

    func testImagePageFitsWidthAndZooms() {
        let page = TerminalPreviewPage.image(
            fileName: "my shot \"1\".png",
            style: TerminalPreviewPage.Style(theme: .voicemuxDark, fontSize: 12)
        )
        XCTAssertTrue(page.contains("<img src=\"my%20shot%20%221%22.png\""), page)
        XCTAssertTrue(page.contains("max-width: 100%"))
        XCTAssertTrue(page.contains("maximum-scale=8"))
        XCTAssertTrue(page.contains("background: #\(String(format: "%06x", TerminalTheme.voicemuxDark.drawerSurfaceHex))"))
    }
}
