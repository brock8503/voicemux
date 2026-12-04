import UIKit
import XCTest
@testable import VoiceMux

final class AgentCaptionInkTests: XCTestCase {
    private let tones: [AgentCaptionInk.Tone] = [.secondary, .accent, .palette(1), .palette(2), .palette(3), .palette(6)]

    private var surfaces: [AgentCaptionInk.Surface] {
        [.drawer, .pill, .toolCard(tint: nil)] + tones.map { .toolCard(tint: $0) }
    }

    func testContrastRatioMatchesWCAG() {
        XCTAssertEqual(AgentCaptionInk.contrastRatio(.black, .white), 21, accuracy: 0.01)
        XCTAssertEqual(AgentCaptionInk.contrastRatio(.white, .white), 1, accuracy: 0.001)
        // #767676 on white is the classic 4.54:1.
        XCTAssertEqual(AgentCaptionInk.contrastRatio(UIColor(voicemuxHex: 0x767676), .white), 4.54, accuracy: 0.01)
    }

    /// Every caption tone the drawer, its chips and its tool cards draw meets AA on what it sits on, in every
    /// theme.
    func testEveryCaptionToneIsLegibleInEveryTheme() {
        for theme in TerminalTheme.allCases {
            for surface in surfaces {
                let background = AgentCaptionInk.surfaceColor(surface, theme: theme)
                for tone in tones {
                    let ink = AgentCaptionInk.uiColor(tone, on: surface, theme: theme)
                    let ratio = AgentCaptionInk.contrastRatio(ink, background)
                    XCTAssertGreaterThanOrEqual(
                        ratio, AgentCaptionInk.minimumContrast,
                        "\(theme) \(tone) on \(surface): \(String(format: "%.2f", ratio)):1"
                    )
                }
            }
        }
    }

    /// The approval card's confirm button and the highlight's tag set text on a fill of palette 3.
    func testTextOnAPaletteFillIsLegibleInEveryTheme() {
        for theme in TerminalTheme.allCases {
            let ink = AgentCaptionInk.inkOnPalette(3, theme: theme)
            let ratio = AgentCaptionInk.contrastRatio(ink, theme.paletteUIColor(3))
            XCTAssertGreaterThanOrEqual(ratio, AgentCaptionInk.minimumContrast, "\(theme): \(String(format: "%.2f", ratio)):1")
        }
    }

    /// Latte's own green and secondary text fall short on the drawer, so they are the ones darkened.
    func testLatteStatusAndChipTextIsDarkenedToReachAA() {
        let theme = TerminalTheme.voicemuxLight
        for (tone, surface) in [(AgentCaptionInk.Tone.palette(2), AgentCaptionInk.Surface.pill),
                                (.palette(2), .drawer)] {
            let background = AgentCaptionInk.surfaceColor(surface, theme: theme)
            let raw = AgentCaptionInk.rawColor(tone, over: background, theme: theme)
            XCTAssertLessThan(AgentCaptionInk.contrastRatio(raw, background), AgentCaptionInk.minimumContrast, "\(tone)")
            let ink = AgentCaptionInk.uiColor(tone, on: surface, theme: theme)
            XCTAssertLessThan(AgentCaptionInk.relativeLuminance(ink), AgentCaptionInk.relativeLuminance(raw), "\(tone) wasn't darkened")
        }
    }

    /// Latte's secondary text is dark enough on its own now (`VoiceMuxAppPalette.sectionHeader`).
    func testLatteSecondaryTextReadsWithoutDarkening() {
        let theme = TerminalTheme.voicemuxLight
        let background = AgentCaptionInk.surfaceColor(.drawer, theme: theme)
        let raw = AgentCaptionInk.rawColor(.secondary, over: background, theme: theme)
        XCTAssertGreaterThanOrEqual(AgentCaptionInk.contrastRatio(raw, background), AgentCaptionInk.minimumContrast)
    }

    /// A tone that already reads well is left as it is.
    func testLegibleToneIsLeftAlone() {
        let theme = TerminalTheme.dracula
        let background = AgentCaptionInk.surfaceColor(.drawer, theme: theme)
        let raw = AgentCaptionInk.rawColor(.palette(2), over: background, theme: theme)
        XCTAssertGreaterThanOrEqual(AgentCaptionInk.contrastRatio(raw, background), AgentCaptionInk.minimumContrast)
        let ink = AgentCaptionInk.uiColor(.palette(2), on: .drawer, theme: theme)
        XCTAssertEqual(AgentCaptionInk.relativeLuminance(ink), AgentCaptionInk.relativeLuminance(raw), accuracy: 0.0001)
    }
}
