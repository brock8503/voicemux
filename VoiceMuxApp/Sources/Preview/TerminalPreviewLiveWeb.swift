import Foundation
import SwiftUI
import UIKit
import WebKit

/// Shared navigation policy for preview web views: in-preview URLs load
/// normally, deliberate link taps to external http(s) destinations open in
/// the system browser, everything else is cancelled.
struct TerminalPreviewWebLinkPolicy {
    let allowsNavigation: @MainActor (URL) -> Bool
    let openExternalURL: @MainActor (URL) -> Void

    @MainActor
    func decidePolicy(
        for navigationAction: WKNavigationAction
    ) -> WKNavigationActionPolicy {
        if let url = navigationAction.request.url, allowsNavigation(url) {
            return .allow
        }
        routeExternally(navigationAction)
        return .cancel
    }

    @MainActor
    func handleCreateWebView(
        _ webView: WKWebView,
        for navigationAction: WKNavigationAction
    ) {
        if let url = navigationAction.request.url, allowsNavigation(url) {
            webView.load(navigationAction.request)
        } else {
            routeExternally(navigationAction)
        }
    }

    // Only deliberate link taps may leave the preview; programmatic
    // redirects and auto-loading frames stay cancelled.
    @MainActor
    private func routeExternally(_ navigationAction: WKNavigationAction) {
        guard navigationAction.navigationType == .linkActivated,
              let url = navigationAction.request.url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return }
        openExternalURL(url)
    }
}

@MainActor
func reloadTerminalPreviewWebView(
    _ webView: WKWebView,
    ifRequested generation: UInt,
    lastGeneration: inout UInt,
    fallbackURL: URL
) {
    guard lastGeneration != generation else { return }
    lastGeneration = generation
    if webView.reloadFromOrigin() == nil {
        webView.load(URLRequest(url: webView.url ?? fallbackURL))
    }
}

enum TerminalPreviewLiveWebError: LocalizedError, Equatable, Sendable {
    case invalidLocalURL

    var errorDescription: String? {
        "The localhost preview address is invalid."
    }
}

final class TerminalPreviewLiveWebResource: @unchecked Sendable, Equatable {
    /// The address as the terminal printed it, on the server.
    let target: TerminalPreviewLocalhostTarget
    let localURL: URL
    let localPort: Int

    private let closeForward: @Sendable () async throws -> Void
    private let lock = NSLock()
    private var closed = false

    init(
        target: TerminalPreviewLocalhostTarget,
        localPort: Int,
        closeForward: @escaping @Sendable () async throws -> Void
    ) throws {
        guard (1...Int(UInt16.max)).contains(localPort),
              var components = URLComponents(url: target.url, resolvingAgainstBaseURL: false)
        else { throw TerminalPreviewLiveWebError.invalidLocalURL }
        components.host = "127.0.0.1"
        components.port = localPort
        // Preserve the existing policy: URL userinfo is not forwarded into Preview.
        components.user = nil
        components.password = nil
        if components.percentEncodedPath.isEmpty { components.percentEncodedPath = "/" }
        guard let localURL = components.url else { throw TerminalPreviewLiveWebError.invalidLocalURL }
        self.target = target
        self.localURL = localURL
        self.localPort = localPort
        self.closeForward = closeForward
    }

    /// The address of a page the view loaded, as the server names it: the forward's `127.0.0.1:<local port>` is
    /// the printed host and port again, for the address bar. The printed address for anything else.
    func displayURL(for loaded: URL?) -> URL {
        guard let loaded, loaded.host == "127.0.0.1", loaded.port == localPort,
              var components = URLComponents(url: loaded, resolvingAgainstBaseURL: false),
              let printed = URLComponents(url: target.url, resolvingAgainstBaseURL: false)
        else { return target.url }
        components.scheme = printed.scheme
        components.host = printed.host
        components.port = printed.port
        return components.url ?? target.url
    }

    static func == (
        lhs: TerminalPreviewLiveWebResource,
        rhs: TerminalPreviewLiveWebResource
    ) -> Bool {
        lhs === rhs
    }

    func close() {
        let shouldClose: Bool = lock.withLock {
            guard !closed else { return false }
            closed = true
            return true
        }
        guard shouldClose else { return }
        let closeForward = closeForward
        Task {
            do {
                try await closeForward()
            } catch {
                VoiceMuxLog.closeFailed(.ssh, "preview.liveWebForwardCloseFailed", error: error)
            }
        }
    }

    deinit {
        close()
    }
}

struct TerminalPreviewLiveWebClient: Sendable {
    private let openHandler: @Sendable (
        TerminalPreviewLocalhostTarget
    ) async throws -> TerminalPreviewLiveWebResource

    init(
        open: @escaping @Sendable (
            TerminalPreviewLocalhostTarget
        ) async throws -> TerminalPreviewLiveWebResource
    ) {
        self.openHandler = open
    }

    init(provider: VoiceMuxPooledLiveForwardProvider) {
        self.init { target in
            let handle = try await provider.openForward(
                to: try VoiceMuxSSHDirectTCPIPTarget(
                    host: target.host,
                    port: target.port
                )
            )
            do {
                return try TerminalPreviewLiveWebResource(
                    target: target,
                    localPort: handle.localPort,
                    closeForward: handle.close
                )
            } catch {
                do {
                    try await handle.close()
                } catch {
                    VoiceMuxLog.closeFailed(.ssh, "preview.liveWebFailedOpenCloseFailed", error: error)
                }
                throw error
            }
        }
    }

    func open(
        _ target: TerminalPreviewLocalhostTarget
    ) async throws -> TerminalPreviewLiveWebResource {
        try await openHandler(target)
    }
}

/// A server's localhost address in the drawer, laid out as a web address is: an address bar with the address as
/// printed and a reload button, over the page.
struct TerminalPreviewLiveWebPane: View {
    let resource: TerminalPreviewLiveWebResource
    let reloadGeneration: UInt
    @ObservedObject var state: TerminalPreviewWebState
    let onReload: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            TerminalPreviewAddressBar(
                text: (state.url ?? resource.target.url).absoluteString,
                onReload: onReload
            )
            .terminalPreviewDrawerTouches(.bar)
            TerminalPreviewLiveWebView(resource: resource, reloadGeneration: reloadGeneration, state: state)
                .accessibilityIdentifier("terminal.preview.webPage")
        }
    }
}

struct TerminalPreviewLiveWebView: UIViewRepresentable {
    let resource: TerminalPreviewLiveWebResource
    let reloadGeneration: UInt
    /// The page's title and address, for the drawer's header and address bar.
    var state: TerminalPreviewWebState?

    func makeCoordinator() -> Coordinator {
        Coordinator(
            resource: resource,
            reloadGeneration: reloadGeneration
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let webView = Self.makeWebView()
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        if let state {
            state.title = nil
            state.url = resource.target.url
            context.coordinator.observe(webView, into: state, resource: resource)
        }
        webView.load(URLRequest(url: resource.localURL))
        return webView
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.observations.removeAll()
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        reloadTerminalPreviewWebView(
            webView,
            ifRequested: reloadGeneration,
            lastGeneration: &context.coordinator.reloadGeneration,
            fallbackURL: resource.localURL
        )
    }

    static func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.allowsBackForwardNavigationGestures = true
        // Someone else's page, drawn as Safari draws it: on its own background, or on the default canvas (white,
        // or dark for a page that asks for a dark color-scheme). A transparent view put a page with no background
        // of its own, black text and all, on the drawer's dark surface.
        webView.isOpaque = true
        return webView
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private let policy: TerminalPreviewWebLinkPolicy
        fileprivate var reloadGeneration: UInt
        fileprivate var observations: [NSKeyValueObservation] = []

        /// Keeps `state` on the page's title and its address as the server names it.
        @MainActor
        func observe(_ webView: WKWebView, into state: TerminalPreviewWebState, resource: TerminalPreviewLiveWebResource) {
            observations = [
                webView.observe(\.title, options: [.new]) { [weak state] webView, _ in
                    MainActor.assumeIsolated { state?.title = webView.title }
                },
                webView.observe(\.url, options: [.new]) { [weak state] webView, _ in
                    MainActor.assumeIsolated {
                        if let url = webView.url { state?.url = resource.displayURL(for: url) }
                    }
                },
            ]
        }

        init(
            resource: TerminalPreviewLiveWebResource,
            reloadGeneration: UInt = 0,
            openExternalURL: @escaping @MainActor (URL) -> Void = {
                UIApplication.shared.open($0)
            }
        ) {
            let localPort = resource.localPort
            self.reloadGeneration = reloadGeneration
            self.policy = TerminalPreviewWebLinkPolicy(
                allowsNavigation: { url in
                    guard let scheme = url.scheme?.lowercased(),
                          scheme == "http" || scheme == "https"
                    else { return false }
                    return url.host == "127.0.0.1" && url.port == localPort
                },
                openExternalURL: openExternalURL
            )
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (
                WKNavigationActionPolicy
            ) -> Void
        ) {
            decisionHandler(policy.decidePolicy(for: navigationAction))
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            policy.handleCreateWebView(webView, for: navigationAction)
            return nil
        }
    }
}
