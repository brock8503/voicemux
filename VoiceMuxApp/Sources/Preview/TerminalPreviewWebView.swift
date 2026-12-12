import SwiftUI
import WebKit

/// What the drawer's web view is showing, for its header and address bar.
@MainActor
final class TerminalPreviewWebState: ObservableObject {
    @Published var title: String?
    @Published var url: URL?
    /// What the title and address are of. The drawer keeps one state across previews, so another link's own
    /// starts with none, not the last page's while its page loads.
    private(set) var candidate: TerminalPreviewCandidate?

    /// The drawer now shows `candidate`: a different one drops the last page's title and address.
    func show(_ candidate: TerminalPreviewCandidate?) {
        guard candidate != self.candidate else { return }
        self.candidate = candidate
        title = nil
        url = nil
    }

    /// The page's title, when it is `candidate`'s page's.
    func title(of candidate: TerminalPreviewCandidate?) -> String? {
        candidate == self.candidate ? title : nil
    }

    /// The page's address, when it is `candidate`'s page's.
    func url(of candidate: TerminalPreviewCandidate?) -> URL? {
        candidate == self.candidate ? url : nil
    }
}

/// A web address in the drawer: an address bar that shows where the page is, which can be selected but not
/// edited, over the page.
struct TerminalPreviewWebView: View {
    let match: TerminalWebLink.Match
    @ObservedObject var state: TerminalPreviewWebState
    let reloadGeneration: UInt
    let onReload: () -> Void

    /// A web view for a page, in the store every web page in the drawer shares.
    static func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = TerminalPreviewWebsiteData.store
        return WKWebView(frame: .zero, configuration: configuration)
    }

    var body: some View {
        VStack(spacing: 0) {
            TerminalPreviewAddressBar(text: state.url?.absoluteString ?? match.printed, onReload: onReload)
                .terminalPreviewDrawerTouches(.bar)
            TerminalPreviewWebPage(url: match.url, state: state, reloadGeneration: reloadGeneration)
                .accessibilityIdentifier("terminal.preview.webPage")
        }
    }
}

/// The web drawers' address bar: the page's whole address, which can be selected but not edited, and a reload
/// button beside it.
struct TerminalPreviewAddressBar: View {
    let text: String
    let onReload: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                Text(text)
                    .font(VoiceMuxFont.footnote.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .accessibilityIdentifier("terminal.preview.urlBar")
            }
            .background(.quaternary, in: Capsule())
            Button(action: onReload) {
                Image(systemName: "arrow.clockwise").terminalPreviewDrawerButton()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Reload")
            .accessibilityIdentifier("terminal.preview.refresh")
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }
}

/// The cookies and storage of the web pages the drawer shows, kept in memory for the app's run and shared by every
/// one of them: a sign-in that sets a cookie on one page, then checks it after a redirect, a reload or a reopened
/// drawer, still finds it. Nothing is written to disk. Live and static previews keep a store each, since a forward's
/// `127.0.0.1` cookies would otherwise reach another server's page on any port.
@MainActor
enum TerminalPreviewWebsiteData {
    static let store: WKWebsiteDataStore = .nonPersistent()
}

/// The page itself, kept apart from the app's other web views: no cookies or storage outlive the app's run, and only
/// web links are followed.
private struct TerminalPreviewWebPage: UIViewRepresentable {
    let url: URL
    let state: TerminalPreviewWebState
    let reloadGeneration: UInt

    func makeCoordinator() -> Coordinator { Coordinator(state: state, reloadGeneration: reloadGeneration) }

    func makeUIView(context: Context) -> WKWebView {
        let webView = TerminalPreviewWebView.makeWebView()
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        context.coordinator.observe(webView)
        context.coordinator.load(url, in: webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.state = state
        guard context.coordinator.requested != url else {
            reloadTerminalPreviewWebView(
                webView,
                ifRequested: reloadGeneration,
                lastGeneration: &context.coordinator.reloadGeneration,
                fallbackURL: url
            )
            return
        }
        context.coordinator.reloadGeneration = reloadGeneration
        context.coordinator.load(url, in: webView)
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.stopLoading()
        coordinator.observations.removeAll()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var state: TerminalPreviewWebState
        var requested: URL?
        var observations: [NSKeyValueObservation] = []
        var reloadGeneration: UInt

        init(state: TerminalPreviewWebState, reloadGeneration: UInt) {
            self.state = state
            self.reloadGeneration = reloadGeneration
        }

        func load(_ url: URL, in webView: WKWebView) {
            requested = url
            state.url = url
            state.title = nil
            webView.load(URLRequest(url: url))
        }

        func observe(_ webView: WKWebView) {
            observations = [
                webView.observe(\.title, options: [.new]) { [weak self] webView, _ in
                    MainActor.assumeIsolated { self?.state.title = webView.title }
                },
                webView.observe(\.url, options: [.new]) { [weak self] webView, _ in
                    MainActor.assumeIsolated {
                        if let url = webView.url { self?.state.url = url }
                    }
                },
            ]
        }

        /// Web pages, and what they draw themselves from; a link to anything else (mail, a phone number, an app)
        /// goes nowhere.
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            let scheme = navigationAction.request.url?.scheme?.lowercased()
            let allowed: Set<String> = ["http", "https", "about", "blob", "data"]
            decisionHandler(scheme.map(allowed.contains) == true ? .allow : .cancel)
        }

        /// A link meant for a new window opens here.
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
            return nil
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            TerminalPreviewWebLoadFailure.report(error) { [weak webView] in webView?.reload() }
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: any Error
        ) {
            TerminalPreviewWebLoadFailure.report(error) { [weak webView] in webView?.reload() }
        }
    }
}

/// A page the drawer couldn't load. It is logged at error: the user sees the drawer fail, as with a file that
/// won't load (`preview.loadFailed`). Only the error's domain and code: its description and user info can name the
/// address, which is never logged. A load cancelled by the next one isn't a failure. On screen it is a toast with
/// Try Again, as the page would otherwise stay blank.
enum TerminalPreviewWebLoadFailure {
    static let message = "Couldn’t open the page"

    /// False for a load cancelled by the next one, which isn't logged.
    @discardableResult
    static func log(_ error: any Error, logger: VoiceMuxLogger = .shared) -> Bool {
        let error = error as NSError
        guard !(error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled) else { return false }
        logger.log(.error, .terminal, "preview.webLoadFailed", ["error_domain": error.domain, "error_code": error.code])
        return true
    }

    @MainActor
    static func report(
        _ error: any Error,
        toasts: VoiceMuxToastQueue = .shared,
        logger: VoiceMuxLogger = .shared,
        retry: @escaping @MainActor () -> Void
    ) {
        guard log(error, logger: logger) else { return }
        toasts.post(.error, message, action: VoiceMuxToastItem.Action(title: ErrorCopy.tryAgain, run: retry))
    }
}
