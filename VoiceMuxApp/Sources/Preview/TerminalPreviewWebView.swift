import SwiftUI
import WebKit

/// What the drawer's web view is showing, for its header and address bar.
@MainActor
final class TerminalPreviewWebState: ObservableObject {
    @Published var title: String?
    @Published var url: URL?
}

/// A web address in the drawer: an address bar that shows where the page is, which can be selected but not
/// edited, over the page.
struct TerminalPreviewWebView: View {
    let match: TerminalWebLink.Match
    @ObservedObject var state: TerminalPreviewWebState

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                Text(state.url?.absoluteString ?? match.printed)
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
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
            TerminalPreviewWebPage(url: match.url, state: state)
                .accessibilityIdentifier("terminal.preview.webPage")
        }
    }
}

/// The page itself, kept apart from the app's other web views: no cookies or storage outlive it, and only web
/// links are followed.
private struct TerminalPreviewWebPage: UIViewRepresentable {
    let url: URL
    let state: TerminalPreviewWebState

    func makeCoordinator() -> Coordinator { Coordinator(state: state) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        context.coordinator.observe(webView)
        context.coordinator.load(url, in: webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.state = state
        guard context.coordinator.requested != url else { return }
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

        init(state: TerminalPreviewWebState) {
            self.state = state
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
            logFailure(error)
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: any Error
        ) {
            logFailure(error)
        }

        /// Only the error's domain and code: its description can name the address, which is never logged.
        private func logFailure(_ error: any Error) {
            let error = error as NSError
            guard !(error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled) else { return }
            VoiceMuxLog.warning(.terminal, "preview.webLoadFailed", ["error_domain": error.domain, "error_code": error.code])
        }
    }
}
