import UIKit
import XCTest
@testable import VoiceMux

/// Errors are the theme's red (palette 1), warnings its yellow (palette 3), each made legible on the theme's
/// surfaces; without a theme, the system's.
final class ErrorSeverityTests: XCTestCase {
    func testErrorIsPaletteOneAndWarningIsPaletteThreeWhereTheyRead() {
        let theme = TerminalTheme.dracula
        XCTAssertEqual(rgb(ErrorSeverity.error.uiColor(for: theme)), rgb(theme.paletteUIColor(1)))
        XCTAssertEqual(rgb(ErrorSeverity.warning.uiColor(for: theme)), rgb(theme.paletteUIColor(3)))
    }

    func testNoThemeFallsBackToSystemColours() {
        XCTAssertEqual(ErrorSeverity.error.uiColor(for: nil), .systemRed)
        XCTAssertEqual(ErrorSeverity.warning.uiColor(for: nil), .systemOrange)
        XCTAssertEqual(ErrorSeverity.progress.uiColor(for: nil), .secondaryLabel)
    }

    /// Glyphs, edges and tints read at 3:1 (WCAG's bar for graphics), text at 4.5:1.
    func testEveryBuiltInThemeReadsOnItsSurfaces() {
        for theme in TerminalTheme.allCases {
            for severity in [ErrorSeverity.error, .warning] {
                for surface in ErrorSeverity.surfaces(of: theme) {
                    let graphic = AgentCaptionInk.contrastRatio(severity.uiColor(for: theme), surface)
                    XCTAssertGreaterThanOrEqual(graphic, 3, "\(severity) in \(theme): \(graphic)")
                    let text = AgentCaptionInk.contrastRatio(severity.textUIColor(for: theme), surface)
                    XCTAssertGreaterThanOrEqual(text, 4.5, "\(severity) text in \(theme): \(text)")
                }
            }
        }
    }

    func testAColourThatAlreadyReadsIsLeftAlone() {
        // Latte's red is the deep #d20f39, legible on its pale page as it is.
        let theme = TerminalTheme.voicemuxLight
        XCTAssertEqual(rgb(ErrorSeverity.error.uiColor(for: theme)), rgb(theme.paletteUIColor(1)))
    }

    /// Latte's yellow is far too light for words on its pale page; it is darkened, not greyed: most of the colour
    /// stays, and the hue stays within 15° (a dark yellow can't stay exactly yellow in sRGB; Latte's turns 12°).
    func testADarkenedColourKeepsItsHue() {
        for theme in TerminalTheme.allCases {
            for (severity, index) in [(ErrorSeverity.error, 1), (.warning, 3)] {
                let original = OKLab(hex: theme.paletteHex(index))
                let text = OKLab(hex: hex(severity.textUIColor(for: theme)))
                let turn = abs(remainder(atan2(text.b, text.a) - atan2(original.b, original.a), 2 * .pi)) * 180 / .pi
                XCTAssertLessThan(turn, 15, "\(severity) in \(theme) turned \(turn)°")
                let chroma = { (lab: OKLab) in (lab.a * lab.a + lab.b * lab.b).squareRoot() }
                XCTAssertGreaterThan(chroma(text), chroma(original) * 0.5, "\(severity) in \(theme) greyed")
            }
        }
    }

    func testGlyphs() {
        XCTAssertEqual(ErrorSeverity.error.systemImage, "exclamationmark.octagon.fill")
        XCTAssertEqual(ErrorSeverity.warning.systemImage, "exclamationmark.triangle.fill")
        XCTAssertEqual(ErrorSeverity.progress.systemImage, "arrow.clockwise")
    }

    func testReasonSeverities() {
        func reason(_ kind: TerminalDisconnectReason.Kind, offline: Bool = false) -> TerminalDisconnectReason {
            TerminalDisconnectReason(kind: kind, message: "m", isOffline: offline)
        }
        XCTAssertEqual(reason(.serverUnreachable, offline: true).severity, .warning)
        XCTAssertEqual(reason(.sessionEnded).severity, .warning)
        XCTAssertEqual(reason(.verificationExpired).severity, .warning)
        XCTAssertEqual(reason(.serverUnreachable).severity, .error)
        XCTAssertEqual(reason(.authentication).severity, .error)
        XCTAssertEqual(reason(.backendUnavailable(.tmux)).severity, .error)
        XCTAssertEqual(reason(.runtime).severity, .error)
        XCTAssertEqual(hostKey(.unknown).severity, .warning, "a first-seen key is routine")
        XCTAssertEqual(hostKey(.changed).severity, .error, "a changed key can mean someone is in the middle")
    }

    func testThePanelTakesTheReasonsSeverity() {
        let changed = GhosttyRepairPanelContent(reason: hostKey(.changed), sessionName: "s", serverName: "x")
        XCTAssertEqual(changed.severity, .error)
        let ended = GhosttyRepairPanelContent(
            reason: TerminalDisconnectReason(kind: .sessionEnded, message: "m"), sessionName: "s", serverName: "x"
        )
        XCTAssertEqual(ended.severity, .warning)
    }

    private func rgb(_ color: UIColor) -> [Int] {
        let (red, green, blue, _) = color.rgba
        return [red, green, blue].map { Int(($0 * 255).rounded()) }
    }

    private func hex(_ color: UIColor) -> UInt32 {
        rgb(color).reduce(0) { $0 << 8 | UInt32($1) }
    }

    private func hostKey(_ kind: SSHHostKeyTrustChallenge.Kind) -> TerminalDisconnectReason {
        TerminalDisconnectReason(
            kind: .hostKey,
            message: "m",
            hostKeyChallenge: SSHHostKeyTrustChallenge(
                kind: kind, serverID: UUID(), host: "h", trustedKeyType: nil, trustedOpenSSHPublicKey: nil,
                receivedKeyType: "ssh-ed25519", receivedOpenSSHPublicKey: "ssh-ed25519 AAAA"
            )
        )
    }
}
