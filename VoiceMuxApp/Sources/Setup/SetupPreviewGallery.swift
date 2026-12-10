#if DEBUG
import SwiftUI

/// Every setup preview part on one screen, for UI tests and screenshots before the setup wizard shows them:
/// `VOICEMUX_UI_TEST_SETUP_PREVIEW_GALLERY=<theme raw value>` launches into it in place of the app.
struct SetupPreviewGallery: View {
    let theme: TerminalTheme

    /// The gallery the launch asks for, if any.
    static var requested: SetupPreviewGallery? {
        guard let raw = VoiceMuxProcessEnvironment.current["VOICEMUX_UI_TEST_SETUP_PREVIEW_GALLERY"] else { return nil }
        return SetupPreviewGallery(theme: TerminalTheme(rawValue: raw) ?? .dracula)
    }

    /// A tmux menu as a plugin user might write one: symbols on every entry, and a divider.
    static let sampleTmuxMenu = TmuxMenu(
        name: "git", label: "git", symbol: nil,
        entries: [
            .alias(alias("status", "Status", "checkmark.circle")),
            .alias(alias("diff", "Diff", "plus.forwardslash.minus")),
            .divider,
            .alias(alias("push", "Push", "arrow.up.circle")),
        ]
    )

    private static func alias(_ name: String, _ label: String, _ symbol: String) -> TmuxAlias {
        TmuxAlias(
            name: name, label: label, symbol: symbol, hint: nil, action: .send([.text("git \(name)")]),
            sourceText: "git \(name)"
        )
    }

    private var settings: TerminalSettings {
        var settings = TerminalSettings.default
        settings.theme = theme
        settings.composerBase = [.key(.history), .key(.tab), .key(.arrowUp)]
        return settings
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                section("Composer") { SetupComposerPreview(settings: settings) }
                section("Toolbar") { SetupToolbarPreview(settings: settings) }
                section("History menu") { SetupMenuPreview(settings: settings, menu: .sample) }
                section("tmux menu") { SetupMenuPreview(settings: settings, menu: .tmux(Self.sampleTmuxMenu)) }
            }
            .padding(16)
        }
        .libraryHomeGroupedScrollBackground()
        .voicemuxAppTheme(theme)
        .accessibilityIdentifier("setup.preview.gallery")
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(VoiceMuxFont.caption)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            content()
        }
    }
}
#endif
