import Foundation
import UIKit
import WebKit
import XCTest

@testable import VoiceMux

final class TerminalPreviewLiveWebTests: XCTestCase {
    @MainActor
    func testWebViewEnablesBackForwardNavigationGestures() {
        let webView = TerminalPreviewLiveWebView.makeWebView()

        XCTAssertTrue(webView.allowsBackForwardNavigationGestures)
    }

    /// A page with no background of its own is drawn on white, as Safari draws it, not on the drawer's dark surface
    /// behind; one that asks for a dark color-scheme is drawn dark. The phone is in dark mode for both.
    @MainActor
    func testAPageIsDrawnOnItsOwnCanvasNotTheDrawers() async throws {
        let plain = try await canvasColor(of: "<p>Black text and no background.</p>") { $0.brightness > 0.95 }
        XCTAssertGreaterThan(plain.brightness, 0.95, "a page with no background isn't on white: \(plain)")

        let dark = try await canvasColor(of: "<meta name=\"color-scheme\" content=\"dark\"><p>Text.</p>") {
            $0.brightness < 0.3 && $0.red < 0.3
        }
        XCTAssertLessThan(dark.brightness, 0.3, "a dark color-scheme page isn't dark: \(dark)")
        XCTAssertLessThan(dark.red, 0.3, "the page lets what's behind it, red here, show through: \(dark)")
            }

    /// The color the live web view draws `html` on, in a window in dark mode with red behind the view, below
    /// the page's text: the first one drawn the same twice that is `expected`, else the last drawn the same twice.
    @MainActor
    private func canvasColor(
        of html: String,
        expected: (Canvas) -> Bool
    ) async throws -> Canvas {
        // A window in the test host's scene, so it is on screen and draws.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
        window.overrideUserInterfaceStyle = .dark
        window.backgroundColor = .red
        let webView = TerminalPreviewLiveWebView.makeWebView()
        webView.frame = window.bounds
        window.addSubview(webView)
        window.isHidden = false
        defer { window.isHidden = true }
        webView.loadHTMLString("<!doctype html><html><head>\(html)</head></html>", baseURL: nil)
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(100))
            let state = try? await webView.evaluateJavaScript("document.readyState") as? String
            if state == "complete", !webView.isLoading { break }
        }
        // Until the web view has painted the page, a snapshot draws nothing or black, and a busy Mac can take
        // seconds; black is also what a dark page paints, so wait for the color expected, up to 5 s.
        var last: [UInt8]?
        var settled: Canvas?
        for _ in 0..<50 {
            try await Task.sleep(for: .milliseconds(100))
            guard let pixel = try drawnPixel(of: window), pixel[3] == 255 else { last = nil; continue }
            if pixel == last {
                let (red, green, blue) = (CGFloat(pixel[0]), CGFloat(pixel[1]), CGFloat(pixel[2]))
                let canvas: Canvas = (brightness: (red + green + blue) / (3 * 255), red: red / 255)
                if expected(canvas) { return canvas }
                settled = canvas
            }
            last = pixel
        }
        guard let settled else { throw CanvasNotDrawn() }
        return settled
    }

    /// A drawn canvas color: its mean brightness and its red, 0 to 1.
    private typealias Canvas = (brightness: CGFloat, red: CGFloat)

    /// No snapshot drew the page, opaque and the same twice, within 5 s.
    private struct CanvasNotDrawn: Error {}

    /// The window's pixel below the page's text as drawn on screen, the web view's content included, over the dark
    /// window behind it; nil when the snapshot drew nothing.
    @MainActor
    private func drawnPixel(of window: UIWindow) throws -> [UInt8]? {
        var drawn = false
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
        let image = renderer.image { _ in drawn = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
        guard drawn else { return nil }
        let cgImage = try XCTUnwrap(image.cgImage)
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        // Near the bottom right, where no text is.
        let spot = CGRect(x: Int(Double(cgImage.width) * 0.8), y: Int(Double(cgImage.height) * 0.8), width: 1, height: 1)
        let crop = try XCTUnwrap(cgImage.cropping(to: spot))
        context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return pixel
    }

    /// The address bar shows a page's address as the server names it, not the forward's local one.
    func testThePageAddressIsShownAsPrinted() throws {
        let target = try XCTUnwrap(TerminalPreviewLocalhostTarget(selection: "http://localhost:8765/index.html?a=1&b=2"))
        let resource = try TerminalPreviewLiveWebResource(target: target, localPort: 54321, closeForward: {})
        XCTAssertEqual(resource.displayURL(for: resource.localURL).absoluteString, "http://localhost:8765/index.html?a=1&b=2")
        XCTAssertEqual(
            resource.displayURL(for: URL(string: "http://127.0.0.1:54321/docs/next.html#top")).absoluteString,
            "http://localhost:8765/docs/next.html#top",
            "a link followed in the page"
        )
        XCTAssertEqual(resource.displayURL(for: nil), target.url)
        XCTAssertEqual(resource.displayURL(for: URL(string: "http://127.0.0.1:9/x")), target.url, "another port")
    }

    func testClientRoutesLocalhostTargetsToLiveWeb() async throws {
        let client = TerminalPreviewClient(
            loadFile: { _ in throw LiveWebRouteError.file },
            openStaticHTML: { _ in throw LiveWebRouteError.html },
            openLiveWeb: { target in
                try TerminalPreviewLiveWebResource(
                    target: target,
                    localPort: 54321,
                    closeForward: {}
                )
            }
        )
        let target = try XCTUnwrap(
            TerminalPreviewCandidate(
                selection: "http://localhost:3000/app?tab=1"
            )?.localhostTarget
        )

        let resource = try await client.openLiveWeb(target)

        guard case .liveWeb(let liveWeb) = resource else {
            return XCTFail("localhost target should open a live web resource")
        }
        XCTAssertEqual(
            liveWeb.localURL.absoluteString,
            "http://127.0.0.1:54321/app?tab=1"
        )
        XCTAssertNil(resource.shareURL)
    }

    func testClientWithoutForwardCapabilityRefusesLiveWeb() async throws {
        let client = TerminalPreviewClient(
            loadFile: { _ in throw LiveWebRouteError.file },
            openStaticHTML: { _ in throw LiveWebRouteError.html }
        )
        let target = try XCTUnwrap(
            TerminalPreviewCandidate(selection: "http://localhost:3000")?
                .localhostTarget
        )

        do {
            _ = try await client.openLiveWeb(target)
            XCTFail("missing forward capability should refuse live web")
        } catch let error as VoiceMuxSFTPClientError {
            XCTAssertEqual(error, .sessionUnavailable)
        }
    }

    func testForwardedURLPreservesPathQueryAndFragment() throws {
        let cases: [(String, String)] = [
            ("http://localhost:3000?token=abc", "http://127.0.0.1:54321/?token=abc"),
            ("http://localhost:3000/#/settings", "http://127.0.0.1:54321/#/settings"),
            ("http://localhost:3000/docs?tab=2#section", "http://127.0.0.1:54321/docs?tab=2#section"),
            ("http://localhost:3000/a%2Fb/%2520?q=a+b&q=%2B#part%20two", "http://127.0.0.1:54321/a%2Fb/%2520?q=a+b&q=%2B#part%20two"),
            ("http://localhost:3000?", "http://127.0.0.1:54321/?"),
            ("http://localhost:3000#", "http://127.0.0.1:54321/#"),
            ("localhost:3000?token=abc#/settings", "http://127.0.0.1:54321/?token=abc#/settings"),
        ]
        for (value, expected) in cases {
            let target = try XCTUnwrap(TerminalPreviewCandidate(selection: value)?.localhostTarget)
            let resource = try TerminalPreviewLiveWebResource(target: target, localPort: 54321, closeForward: {})
            XCTAssertEqual(resource.localURL.absoluteString, expected, value)
            resource.close()
        }
    }

    @MainActor
    func testSessionOpensLocalhostWithoutPathResolutionAndClosesForwardOnce() async throws {
        let closes = LiveWebCloseCounter()
        let resolutions = LiveWebCloseCounter()
        let client = TerminalPreviewClient(
            loadFile: { _ in throw LiveWebRouteError.file },
            openStaticHTML: { _ in throw LiveWebRouteError.html },
            openLiveWeb: { target in
                try TerminalPreviewLiveWebResource(
                    target: target,
                    localPort: 54321,
                    closeForward: { await closes.increment() }
                )
            }
        )
        let session = TerminalPreviewSession(
            client: client,
            serverDisplayName: "Server"
        )
        let candidate = try XCTUnwrap(
            TerminalPreviewCandidate(selection: "http://127.0.0.1:5173/")
        )

        session.open(
            candidate,
            resolvingPathWith: {
                await resolutions.increment()
                return "/unused"
            }
        )
        try await waitUntilLiveWeb("live web resource did not become ready") {
            if case .ready(_, .liveWeb) = session.state { return true }
            return false
        }
        let resolutionCount = await resolutions.value()
        XCTAssertEqual(resolutionCount, 0)

        session.close()
        for _ in 0..<100 {
            if await closes.value() == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let closeCount = await closes.value()
        XCTAssertEqual(closeCount, 1)
    }

    func testResourceClosesForwardOnceAcrossCloseAndRelease() async throws {
        let closes = LiveWebCloseCounter()
        var resource: TerminalPreviewLiveWebResource? =
            try TerminalPreviewLiveWebResource(
                target: XCTUnwrap(TerminalPreviewCandidate(selection: "http://localhost:3000/")?.localhostTarget),
                localPort: 54321,
                closeForward: { await closes.increment() }
            )

        resource?.close()
        resource?.close()
        resource = nil

        for _ in 0..<100 {
            if await closes.value() == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(50))
        let closeCount = await closes.value()
        XCTAssertEqual(closeCount, 1)
    }

    @MainActor
    func testCoordinatorAllowsLocalOriginAndRoutesExternalLinkTaps() throws {
        let resource = try TerminalPreviewLiveWebResource(
            target: XCTUnwrap(TerminalPreviewCandidate(selection: "http://localhost:3000/")?.localhostTarget),
            localPort: 54321,
            closeForward: {}
        )
        let recorder = LiveWebPolicyRecorder()
        let coordinator = TerminalPreviewLiveWebView.Coordinator(
            resource: resource,
            openExternalURL: { recorder.opened.append($0) }
        )
        let webView = WKWebView()
        let record: @MainActor @Sendable (WKNavigationActionPolicy) -> Void = {
            recorder.policies.append($0)
        }
        let externalLink = URL(string: "https://example.com/docs")!

        coordinator.webView(
            webView,
            decidePolicyFor: LiveWebNavigationActionStub(
                url: URL(string: "http://127.0.0.1:54321/next")!,
                type: .other
            ),
            decisionHandler: record
        )
        coordinator.webView(
            webView,
            decidePolicyFor: LiveWebNavigationActionStub(
                url: externalLink,
                type: .linkActivated
            ),
            decisionHandler: record
        )
        coordinator.webView(
            webView,
            decidePolicyFor: LiveWebNavigationActionStub(
                url: URL(string: "http://127.0.0.1:9999/other-port")!,
                type: .other
            ),
            decisionHandler: record
        )

        XCTAssertEqual(recorder.policies, [.allow, .cancel, .cancel])
        XCTAssertEqual(recorder.opened, [externalLink])
    }
}

@MainActor
private final class LiveWebPolicyRecorder {
    var policies: [WKNavigationActionPolicy] = []
    var opened: [URL] = []
}

private enum LiveWebRouteError: Error, Equatable {
    case file
    case html
}

private actor LiveWebCloseCounter {
    private var count = 0

    func increment() {
        count += 1
    }

    func value() -> Int {
        count
    }
}

private final class LiveWebNavigationActionStub: WKNavigationAction {
    private let url: URL
    private let type: WKNavigationType

    init(url: URL, type: WKNavigationType) {
        self.url = url
        self.type = type
        super.init()
    }

    override var request: URLRequest { URLRequest(url: url) }
    override var navigationType: WKNavigationType { type }
}

@MainActor
private func waitUntilLiveWeb(
    _ message: String,
    timeout: Duration = .seconds(2),
    condition: @escaping @MainActor () -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !condition() {
        if clock.now >= deadline {
            XCTFail(message)
            return
        }
        try await Task.sleep(for: .milliseconds(10))
    }
}
