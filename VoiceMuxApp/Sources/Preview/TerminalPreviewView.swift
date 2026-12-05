import SwiftUI

/// A file or page the terminal printed, in the preview drawer.
struct TerminalPreviewView: View {
    @ObservedObject var session: TerminalPreviewSession
    let terminalTheme: TerminalTheme
    @State private var webReloadGeneration: UInt = 0

    let fontSize: Double
    @State private var detent: PresentationDetent = .medium

    var body: some View {
        TerminalPreviewDrawer(
            title: session.currentCandidate?.filename ?? "Preview",
            subtitle: session.currentDirectory,
            titleIdentifier: "terminal.preview.title",
            leading: {
                if case .ready(_, let resource) = session.state, let shareURL = resource.shareURL {
                    ShareLink(item: shareURL) {
                        Image(systemName: "square.and.arrow.up").terminalPreviewDrawerButton()
                    }
                    .accessibilityLabel("Share")
                    .accessibilityIdentifier("terminal.preview.share")
                }
            },
            trailing: {
                Button(action: refreshPreview) {
                    Image(systemName: "arrow.clockwise").terminalPreviewDrawerButton()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Refresh")
                .accessibilityIdentifier("terminal.preview.refresh")
            },
            content: {
                content
                    .background(terminalTheme.terminalSurfaceBackground)
                    .ignoresSafeArea(edges: .bottom)
            }
        )
        .terminalPreviewDrawerPresentation(terminalTheme, detent: $detent)
    }

    private var pageStyle: TerminalPreviewPage.Style {
        TerminalPreviewPage.Style(theme: terminalTheme, fontSize: fontSize)
    }

    @ViewBuilder
    private var content: some View {
        switch session.state {
        case .idle:
            EmptyView()
        case .loading:
            ProgressView("Opening preview…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("terminal.preview.loading")
        case .ready(_, let resource):
            Group {
                switch resource {
                case .file(let file):
                    GhosttyQuickLookPreview(resource: file)
                case .text(_, let text):
                    TerminalPreviewDocumentView(content: .text(text), style: pageStyle)
                case .image(let file):
                    TerminalPreviewDocumentView(content: .image(file), style: pageStyle)
                case .staticHTML(let html):
                    TerminalPreviewStaticHTMLView(
                        resource: html,
                        reloadGeneration: webReloadGeneration
                    )
                case .liveWeb(let liveWeb):
                    TerminalPreviewLiveWebView(
                        resource: liveWeb,
                        reloadGeneration: webReloadGeneration
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("terminal.preview.content")
        case .failed(_, let message):
            VStack(spacing: 14) {
                Image(systemName: "doc.questionmark")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("Preview unavailable")
                    .font(VoiceMuxFont.headline)
                Text(message)
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Retry", action: session.restart)
                    .buttonStyle(.borderedProminent)
                    .tint(VoiceMuxAccent.fill)
                    .accessibilityIdentifier("terminal.preview.retry")
            }
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("terminal.preview.failure")
        }
    }

    private func refreshPreview() {
        switch session.state {
        case .ready(_, let resource):
            switch resource {
            case .file, .text, .image:
                session.restart()
            case .staticHTML, .liveWeb:
                webReloadGeneration &+= 1
            }
        case .idle, .loading, .failed:
            session.restart()
        }
    }
}
