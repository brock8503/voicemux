import SwiftUI

/// A file or page the terminal printed, in the preview drawer.
struct TerminalPreviewView: View {
    @ObservedObject var session: TerminalPreviewSession
    let terminalTheme: TerminalTheme
    @State private var webReloadGeneration: UInt = 0

    /// The session's effective settings, live: the pages take the terminal's face and size from them.
    let terminalSettings: TerminalSettings
    @State private var detent: PresentationDetent = .medium

    @StateObject private var webState = TerminalPreviewWebState()
    @Environment(\.openURL) private var openURL
    /// A phone's terminal size follows Dynamic Type: reading it here redraws the page at the new size.
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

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
                        openURL(pageURL ?? webLink.url)
                    } label: {
                        Image(systemName: "safari").terminalPreviewDrawerButton()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open in Safari")
                    .accessibilityIdentifier("terminal.preview.openInSafari")
                } else if localhostTarget == nil {
                    // A web drawer's reload is beside its address bar.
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
        .onChange(of: session.currentCandidate, initial: true) { _, candidate in webState.show(candidate) }
        .terminalPreviewDrawerPresentation(terminalTheme, detent: $detent)
        // Where the sheet starts, through its detents and drags, for the terminal behind it.
        .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).minY }, action: { session.drawerTop = $0 })
        .onDisappear { session.drawerTop = nil }
    }

    /// The page's own title and address, once the page on show has them; never another link's.
    private var pageTitle: String? { webState.title(of: session.currentCandidate) }
    private var pageURL: URL? { webState.url(of: session.currentCandidate) }

    /// The web address on show, if the drawer shows one.
    private var webLink: TerminalWebLink.Match? {
        session.currentCandidate?.webLink
    }

    /// The server's localhost address on show, if the drawer shows one.
    private var localhostTarget: TerminalPreviewLocalhostTarget? {
        session.currentCandidate?.localhostTarget
    }

    /// A page's own title once it has one, else the file's name or the address's host.
    private var title: String {
        if webLink != nil || localhostTarget != nil, let pageTitle, !pageTitle.isEmpty {
            return pageTitle
        }
        return session.currentCandidate?.filename ?? "Preview"
    }

    /// A web page's host, a localhost page's host and port (`localhost:8765`), a file's folder.
    private var subtitle: String? {
        if let webLink { return (pageURL ?? webLink.url).host }
        if let localhostTarget {
            // Under the address itself until the page's title takes its place.
            guard let pageTitle, !pageTitle.isEmpty else { return nil }
            return localhostTarget.displayName
        }
        return session.displayDirectory
    }

    private var shareURL: URL? {
        guard case .ready(_, let resource) = session.state else { return nil }
        if webLink != nil { return pageURL ?? resource.shareURL }
        return resource.shareURL
    }

    private var pageStyle: TerminalPreviewPage.Style {
        _ = dynamicTypeSize
        return TerminalPreviewPage.Style(theme: terminalTheme, settings: terminalSettings)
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
                    TerminalPreviewLiveWebPane(
                        resource: liveWeb,
                        reloadGeneration: webReloadGeneration,
                        state: webState,
                        onReload: refreshPreview
                    )
                case .web(let match):
                    TerminalPreviewWebView(
                        match: match,
                        state: webState,
                        reloadGeneration: webReloadGeneration,
                        onReload: refreshPreview
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // A container, so the address bar's reload keeps its own identifier under this one.
            .accessibilityElement(children: .contain)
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
                Button(ErrorCopy.tryAgain, action: session.restart)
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
