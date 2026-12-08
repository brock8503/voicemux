import CoreGraphics
import XCTest
@testable import VoiceMux

@MainActor
final class TerminalThemePreviewRendererTests: XCTestCase {
    func testPreviewSampleUsesTerminalPaletteForEveryTheme() {
        for theme in TerminalTheme.allCases {
            let output = String(decoding: TerminalThemePreviewSample.output(for: theme), as: UTF8.self)

            XCTAssertNil(output.range(of: #"#[0-9A-Fa-f]{6}"#, options: .regularExpression))
            XCTAssertFalse(output.contains("38;2;"))
            XCTAssertFalse(output.contains("48;2;"))
            XCTAssertTrue(output.contains("\u{1B}[34m#include "))
            XCTAssertTrue(output.contains("\u{1B}[32m<iostream>"))
            XCTAssertTrue(output.contains("\u{1B}[33mint"))
            XCTAssertTrue(output.contains("\u{1B}[0;1;7;34m NORMAL "))
            XCTAssertTrue(output.contains("\u{1B}[0;7m [No Name] \u{1B}[0;48;5;8m\u{1B}[K"))
            XCTAssertTrue(output.contains("\u{1B}[K"))
            XCTAssertTrue(output.contains("\u{1B}[4;28H"))
            XCTAssertTrue(output.contains("std"))
            XCTAssertTrue(output.contains("cout"))
            XCTAssertTrue(output.contains(#""voicemux""#))
        }
    }

    /// The status line reads in every theme: the mode is the background on palette 4 (bold, so 4.3:1 is enough, as
    /// in Latte), the file name the background on the text.
    /// The status line's file isn't a path: a path is drawn in the link colour, which reverse video turns into the
    /// cell's fill, and the contrast below would no longer hold.
    func testPreviewStatusLineFileIsNoLink() {
        XCTAssertFalse(TerminalPreviewTapTarget.looksLikePath("[No Name]"))
        XCTAssertTrue(TerminalPreviewTapTarget.looksLikePath("test.cpp"), "the rule changed: recheck what this guards")
    }

    func testPreviewStatusLineReadsInEveryTheme() {
        func luminance(_ hex: UInt32) -> Double {
            func channel(_ shift: UInt32) -> Double {
                let v = Double((hex >> shift) & 0xFF) / 255
                return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
        }
        func contrast(_ a: UInt32, _ b: UInt32) -> Double {
            let (l1, l2) = (luminance(a), luminance(b))
            return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
        }
        for theme in TerminalTheme.allCases {
            XCTAssertGreaterThanOrEqual(contrast(theme.terminalBackgroundHex, theme.paletteHex(4)), 4.3, "\(theme) mode")
            XCTAssertGreaterThanOrEqual(
                contrast(theme.terminalBackgroundHex, theme.terminalForegroundHex), 4.5, "\(theme) file name"
            )
        }
    }

    func testRenderRequestUsesRoundedPhysicalPixelSize() throws {
        let request = try XCTUnwrap(TerminalThemePreviewRenderRequest(
            settings: TerminalSettings(fontSize: 11, theme: .voicemuxDark),
            pointSize: CGSize(width: 320.8, height: 132.4),
            scale: 3
        ))

        XCTAssertEqual(request.pointSize, CGSize(width: 320, height: 132))
        XCTAssertEqual(request.pixelWidth, 960)
        XCTAssertEqual(request.pixelHeight, 396)
    }

    func testPreviewContentCreatesRealTerminalSurfaceView() throws {
        let request = try XCTUnwrap(TerminalThemePreviewRenderRequest(
            settings: TerminalSettings(fontSize: 11, theme: .ghosttyDefault),
            pointSize: CGSize(width: 300, height: 120),
            scale: 1
        ))

        let content = try TerminalThemePreviewContent(request: request)

        XCTAssertEqual(content.view.frame.size, request.pointSize)
        XCTAssertEqual(content.view.contentScaleFactor, request.scale)
        XCTAssertEqual(content.view.layer.sublayers?.count, 1)
    }
}
