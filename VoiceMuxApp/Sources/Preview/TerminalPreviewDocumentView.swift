import SwiftUI
import WebKit

/// A file's text or picture in a web view, in the terminal's colours and font. Its pages run no scripts and
/// follow no links.
struct TerminalPreviewDocumentView: UIViewRepresentable {
    enum Content: Equatable {
        case text(TerminalPreviewText)
        case image(TerminalPreviewFileResource)
    }

    let content: Content
    let style: TerminalPreviewPage.Style

    /// The page the image is drawn in, written beside the downloaded picture so the page may read it.
    static let imagePageName = ".voicemux-preview.html"

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .automatic
        webView.navigationDelegate = context.coordinator
        webView.accessibilityIdentifier = "terminal.preview.document"
        load(into: webView, coordinator: context.coordinator)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        guard context.coordinator.loaded != LoadKey(content: content, style: style) else { return }
        load(into: webView, coordinator: context.coordinator)
    }

    private func load(into webView: WKWebView, coordinator: Coordinator) {
        coordinator.loaded = LoadKey(content: content, style: style)
        switch content {
        case .text(let text):
            webView.loadHTMLString(TerminalPreviewPage.text(text, style: style), baseURL: nil)
        case .image(let file):
            let directory = file.url.deletingLastPathComponent()
            let page = directory.appendingPathComponent(Self.imagePageName)
            do {
                try Data(TerminalPreviewPage.image(fileName: file.url.lastPathComponent, style: style).utf8)
                    .write(to: page, options: .atomic)
            } catch {
                VoiceMuxLog.warning(.terminal, "preview.imagePageWriteFailed", error: error)
                webView.loadHTMLString(
                    TerminalPreviewPage.text(
                        TerminalPreviewText(text: "The picture can't be shown: \(error.localizedDescription)", isTruncated: false),
                        style: style
                    ),
                    baseURL: nil
                )
                return
            }
            webView.loadFileURL(page, allowingReadAccessTo: directory)
        }
    }

    struct LoadKey: Equatable {
        let content: Content
        let style: TerminalPreviewPage.Style
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loaded: LoadKey?

        /// Only the page itself loads: a link in it goes nowhere.
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            decisionHandler(navigationAction.navigationType == .other ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            VoiceMuxLog.warning(.terminal, "preview.documentLoadFailed", error: error)
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: any Error
        ) {
            VoiceMuxLog.warning(.terminal, "preview.documentLoadFailed", error: error)
        }
    }
}
