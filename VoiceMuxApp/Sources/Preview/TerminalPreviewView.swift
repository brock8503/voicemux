import SwiftUI

/// A file or page the terminal printed, in the preview drawer.
struct TerminalPreviewView: View {
    @ObservedObject var session: TerminalPreviewSession
    let terminalTheme: TerminalTheme
    @State private var webReloadGeneration: UInt = 0

    let fontSize: Double
    @State private var detent: PresentationDetent = .medium

    @StateObject private var webState = TerminalPreviewWebState()
    @Environment(\.openURL) private var openURL

    var body: some View {
        TerminalPreviewDrawer(
            title: title,
            subtitle: subtitle,
            titleIdentifier: "terminal.preview.title",
            leading: {
                if let shareURL {
                    ShareLink(item: shareURL) {
                        Image(systemName: "square.and.arrow.up").terminalPreviewDrawerButton()
                    }
                    // A share link's own style pads its label, which pushed the symbol off the circle's middle.
                    .buttonStyle(.plain)
                    .accessibilityLabel("Share")
                    .accessibilityIdentifier("terminal.preview.share")
                }
            },
            trailing: {
                if let webLink {
                    Button {
                        openURL(webState.url ?? webLink.url)
                    } label: {
                        Image(systemName: "safari").terminalPreviewDrawerButton()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open in Safari")
                    .accessibilityIdentifier("terminal.preview.openInSafari")
                } else {
                    Button(action: refreshPreview) {
                        Image(systemName: "arrow.clockwise").terminalPreviewDrawerButton()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Refresh")
                    .accessibilityIdentifier("terminal.preview.refresh")
                }
            },
            content: {
                content
                    .background(terminalTheme.drawerSurface)
                    .ignoresSafeArea(edges: .bottom)
            }
        )
        .terminalPreviewDrawerPresentation(terminalTheme, detent: $detent)
    }

    /// The web address on show, if the drawer shows one.
    private var webLink: TerminalWebLink.Match? {
        session.currentCandidate?.webLink
    }

    /// A page's own title once it has one, else the file's name or the address's host.
    private var title: String {
        if webLink != nil, let pageTitle = webState.title, !pageTitle.isEmpty { return pageTitle }
        return session.currentCandidate?.filename ?? "Preview"
    }

    private var subtitle: String? {
        if let webLink { return (webState.url ?? webLink.url).host }
        return session.displayDirectory
    }

    private var shareURL: URL? {
        guard case .ready(_, let resource) = session.state else { return nil }
        if webLink != nil { return webState.url ?? resource.shareURL }
        return resource.shareURL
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
                case .web(let match):
                    TerminalPreviewWebView(match: match, state: webState)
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
            case .staticHTML, .liveWeb, .web:
                webReloadGeneration &+= 1
            }
        case .idle, .loading, .failed:
            session.restart()
        }
    }
}
