import SwiftUI

/// The theme's mini terminal: a small Ghostty surface drawing sample output in `settings`' theme and font size,
/// redrawn as they change. Settings' Theme section and the setup wizard's live preview show it.
struct TerminalMiniPreview: View {
    @StateObject private var renderer = TerminalThemePreviewRenderer()
    @Environment(\.displayScale) private var displayScale

    let settings: TerminalSettings
    /// "Preview" and the theme's name above it, as Settings shows it.
    var showsCaption = true

    /// Tall enough for the sample's six rows: the terminal's font grows with the text size, so this does too, from
    /// 132 points at the default size.
    @ScaledMetric(relativeTo: .body) private var scaledPreviewHeight: CGFloat = 132
    private var previewHeight: CGFloat { max(scaledPreviewHeight, 132) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsCaption {
                caption
            }

            GeometryReader { proxy in
                let pointSize = CGSize(
                    width: max(proxy.size.width, 1),
                    height: previewHeight
                )

                TerminalThemePreviewSurface(
                    state: renderer.state,
                    settings: settings
                )
                .task(id: renderTaskID(pointSize: pointSize)) {
                    renderer.render(
                        settings: settings,
                        pointSize: pointSize,
                        scale: displayScale
                    )
                }
            }
            .frame(height: previewHeight)
        }
    }

    /// "Preview" with the theme's name at the trailing end, or under it where both don't fit on a line, as at the
    /// largest text sizes, rather than the name broken mid-word ("Catppucc" / "in Latte").
    private var caption: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                previewTitle
                Spacer()
                themeName
            }
            VStack(alignment: .leading, spacing: 2) {
                previewTitle
                themeName
            }
        }
    }

    private var previewTitle: some View {
        Text("Preview")
            .font(VoiceMuxFont.headline)
    }

    private var themeName: some View {
        Text(settings.theme.displayName)
            .font(VoiceMuxFont.subheadline)
            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
    }

    private func renderTaskID(pointSize: CGSize) -> String {
        [
            settings.theme.id,
            settings.fontSize.map { String($0) } ?? "default",
            String(Int(pointSize.width.rounded(.down))),
            String(Int(pointSize.height.rounded(.down))),
            String(Int(displayScale.rounded(.toNearestOrAwayFromZero))),
        ].joined(separator: ":")
    }
}

private struct TerminalThemePreviewSurface: View {
    let state: TerminalThemePreviewRenderer.State
    let settings: TerminalSettings

    var body: some View {
        ZStack {
            Color(uiColor: settings.theme.terminalBackgroundUIColor)

            switch state {
            case .idle:
                ProgressView()
                    .controlSize(.small)

            case .ready(let content):
                TerminalThemePreviewContentView(content: content)
                    .id(ObjectIdentifier(content))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Terminal preview")
                    .accessibilityValue("\(content.viewport.columns) columns, \(content.viewport.rows) rows")

            case .failed:
                Label("Preview unavailable", systemImage: "exclamationmark.triangle")
                    .font(VoiceMuxFont.caption)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.primary.opacity(0.12), lineWidth: 1)
        }
    }
}
