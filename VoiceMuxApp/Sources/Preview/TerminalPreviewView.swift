import SwiftUI

/// A file or page the terminal printed, in a sheet over the terminal: half height, the terminal still usable
/// above it, or full height; a swipe down puts it away.
struct TerminalPreviewView: View {
    @ObservedObject var session: TerminalPreviewSession
    let terminalTheme: TerminalTheme
    @State private var webReloadGeneration: UInt = 0

    let fontSize: Double
    @State private var detent: PresentationDetent = .medium

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea(edges: .bottom)
                .background(terminalTheme.terminalSurfaceBackground)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 1) {
                            Text(session.currentCandidate?.filename ?? "Preview")
                                .font(VoiceMuxFont.headline)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if let directory = session.currentDirectory {
                                Text(directory)
                                    .font(VoiceMuxFont.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("terminal.preview.title")
                    }
                    if case .ready(_, let resource) = session.state,
                       let shareURL = resource.shareURL {
                        ToolbarItem(placement: .topBarLeading) {
                            ShareLink(item: shareURL) {
                                Image(systemName: "square.and.arrow.up")
                            }
                            .accessibilityLabel("Share")
                            .accessibilityIdentifier("terminal.preview.share")
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(action: refreshPreview) {
                            Image(systemName: "arrow.clockwise")
                        }
                        .accessibilityLabel("Refresh")
                        .accessibilityIdentifier("terminal.preview.refresh")
                    }
                }
                .toolbarBackground(terminalTheme.terminalSurfaceBackground, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
        }
        .tint(.primary)
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .presentationBackground(terminalTheme.terminalSurfaceBackground)
        .preferredColorScheme(terminalTheme.terminalChromeColorScheme)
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
