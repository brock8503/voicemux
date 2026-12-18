import SwiftUI
import UIKit

/// The composer's B1 look, the drawer's (user pick, 2026-12-17): the light shadow under its glass, its text fading
/// toward its top edge once it scrolls up under it, and a band of the terminal's background over the rows just above
/// it, so they soften where they meet the composer.
enum ComposerChrome {
    static let glassShadow: ChromeShadow? = .light
    static let textFade: TopEdgeFade? = .light
    static let edgeBand: TopEdgeFade? = .light
}

extension View {
    /// The dock's and toolbar's glass and hairline, so the bar reads as part of the same chrome, with the composer's
    /// shadow and, over a terminal, the band at its top edge.
    func ghosttyComposerSurface(
        theme: TerminalTheme?, softensTerminalEdge: Bool, cornerRadius: CGFloat = 28
    ) -> some View {
        background {
            Color.clear.ghosttyChromeGlass(
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                isInteractive: false,
                shadow: ComposerChrome.glassShadow
            )
        }
        .terminalEdgeBand(softensTerminalEdge ? ComposerChrome.edgeBand : nil, theme: theme)
    }

    /// The terminal's background over what lies just above this view, so its rows fade where they meet its top.
    @ViewBuilder
    func terminalEdgeBand(_ fade: TopEdgeFade?, theme: TerminalTheme?) -> some View {
        if let fade {
            let hex = (theme ?? TerminalSettings.default.theme).terminalBackgroundHex
            topEdgeBand(fade, background: Color(uiColor: UIColor(voicemuxHex: hex)))
        } else {
            self
        }
    }
}

extension GhosttyComposerUITextView {
    override func layoutSubviews() {
        super.layoutSubviews()
        fadeTopEdge(ComposerChrome.textFade)
    }

    /// Fades the text over the field's top `fade.height` while it is scrolled up under that edge. At the top of its
    /// text there is no fade, so a short draft's first line shows in full.
    func fadeTopEdge(_ fade: TopEdgeFade?) {
        guard let fade, contentOffset.y > 0, bounds.height > fade.height else {
            if layer.mask != nil { layer.mask = nil }
            return
        }
        let mask = layer.mask as? CAGradientLayer ?? CAGradientLayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.colors = [UIColor.black.withAlphaComponent(fade.edgeOpacity).cgColor, UIColor.black.cgColor]
        mask.locations = [0, NSNumber(value: Double(fade.height / bounds.height))]
        mask.frame = bounds
        CATransaction.commit()
        if layer.mask !== mask { layer.mask = mask }
    }
}
