import UIKit
import XCTest
@testable import VoiceMux

/// The voice screen's activity label ("SPEAKING", "LISTENING") sits in the accent's glow below the orb. It was drawn
/// in the bare accent, about 3.5:1 there in the light theme; it now takes the caption ink, legible on the glow.
final class AgentVoiceActivityInkTests: XCTestCase {
    func testTheActivityLabelIsLegibleOnTheGlowInEveryTheme() {
        for theme in TerminalTheme.allCases {
            let glow = AgentCaptionInk.surfaceColor(.voiceGlow, theme: theme)
            let ink = AgentCaptionInk.uiColor(.accent, on: .voiceGlow, theme: theme)
            let ratio = AgentCaptionInk.contrastRatio(ink, glow)
            XCTAssertGreaterThanOrEqual(
                ratio, AgentCaptionInk.minimumContrast, "\(theme): \(String(format: "%.2f", ratio)):1"
            )
        }
    }

    /// In the light theme the bare accent falls short on the glow, so the label is darkened.
    func testTheLightThemesActivityLabelIsDarkenedOnTheGlow() {
        let theme = TerminalTheme.voicemuxLight
        let glow = AgentCaptionInk.surfaceColor(.voiceGlow, theme: theme)
        let raw = AgentAccent.uiColor(.fill, theme: theme)
        XCTAssertLessThan(AgentCaptionInk.contrastRatio(raw, glow), AgentCaptionInk.minimumContrast)
        let ink = AgentCaptionInk.uiColor(.accent, on: .voiceGlow, theme: theme)
        XCTAssertLessThan(AgentCaptionInk.relativeLuminance(ink), AgentCaptionInk.relativeLuminance(raw))
    }

    /// The glow is the page with the accent over it, darker than a light page and lighter than a dark one.
    func testTheGlowIsThePageTintedByTheAccent() {
        for theme in [TerminalTheme.voicemuxLight, .dracula] {
            let page = AgentCaptionInk.surfaceColor(.drawer, theme: theme)
            let glow = AgentCaptionInk.surfaceColor(.voiceGlow, theme: theme)
            XCTAssertNotEqual(
                AgentCaptionInk.relativeLuminance(page), AgentCaptionInk.relativeLuminance(glow), accuracy: 0.001,
                "\(theme): the glow is the bare page"
            )
        }
    }
}
