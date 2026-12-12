import UIKit
import XCTest
@testable import VoiceMux

/// One badge (the controls audit's P13): caption semibold in a capsule of its tone at 18%, its words legible on that
/// capsule wherever a badge is drawn, in every built-in theme.
@MainActor
final class VoiceMuxBadgeTests: XCTestCase {
    func testEachTonesFillIsTheToneAtEighteenPercent() {
        for theme in TerminalTheme.allCases {
            for tone in VoiceMuxBadge.Tone.allCases {
                let (red, green, blue, _) = VoiceMuxBadge.toneUIColor(tone, theme: theme).rgba
                let (fillRed, fillGreen, fillBlue, alpha) = VoiceMuxBadge.fillUIColor(tone, theme: theme).rgba
                XCTAssertEqual(alpha, 0.18, accuracy: 0.001, "\(theme) \(tone)")
                XCTAssertEqual([fillRed, fillGreen, fillBlue], [red, green, blue], "\(theme) \(tone)")
            }
        }
    }

    func testTheWordsReadAtFourAndAHalfToOneOnTheFillInEveryTheme() {
        for theme in TerminalTheme.allCases {
            for tone in VoiceMuxBadge.Tone.allCases {
                let text = VoiceMuxBadge.textUIColor(tone, theme: theme)
                let fill = VoiceMuxBadge.fillUIColor(tone, theme: theme)
                for surface in ErrorSeverity.surfaces(of: theme) {
                    let ratio = AgentCaptionInk.contrastRatio(text, fill.composited(over: surface))
                    XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(theme) \(tone)")
                }
            }
        }
    }

    func testSuccessAndFailureAreTheThemesGreenAndRed() {
        for theme in TerminalTheme.allCases {
            XCTAssertEqual(
                VoiceMuxBadge.toneUIColor(.failure, theme: theme).voicemuxHexValue,
                ErrorSeverity.error.uiColor(for: theme).voicemuxHexValue,
                "\(theme)"
            )
            let green = OKLab(hex: theme.paletteHex(2))
            let success = OKLab(hex: VoiceMuxBadge.toneUIColor(.success, theme: theme).voicemuxHexValue)
            // Only lightness moves for legibility, so the hue stays the palette's green.
            XCTAssertEqual(success.a, green.a, accuracy: 0.02, "\(theme)")
            XCTAssertEqual(success.b, green.b, accuracy: 0.02, "\(theme)")
        }
    }
}
