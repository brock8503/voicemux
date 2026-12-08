import WebKit
import XCTest

@testable import VoiceMux

/// The preview drawer keeps one web state across previews: a second link starts with no title or address, not the
/// first page's while its own page loads.
@MainActor
final class TerminalPreviewWebStateTests: XCTestCase {
    func testAnotherLinkStartsWithNoTitleOrAddress() throws {
        let first = try XCTUnwrap(TerminalPreviewCandidate(selection: "http://localhost:8765/"))
        let second = try XCTUnwrap(TerminalPreviewCandidate(selection: "http://localhost:3000/docs"))
        let state = TerminalPreviewWebState()

        state.show(first)
        state.title = "First page"
        state.url = URL(string: "http://localhost:8765/index.html")
        XCTAssertEqual(state.title(of: first), "First page")

        // Before the drawer has told the state (the view's change handler runs after the render), the first page's
        // title is still not the second's.
        XCTAssertNil(state.title(of: second))
        XCTAssertNil(state.url(of: second))

        state.show(second)
        XCTAssertNil(state.title)
        XCTAssertNil(state.url)
        XCTAssertNil(state.title(of: second))

        state.title = "Docs"
        state.show(second)
        XCTAssertEqual(state.title(of: second), "Docs", "the same link keeps its page's title")
    }

    /// Two web previews share one store, kept in memory: a sign-in's cookie set on one page is still there for the
    /// next, as when the drawer is closed and opened again mid-sign-in.
    func testTwoWebPreviewsShareOneInMemoryStore() async throws {
        let first = TerminalPreviewWebView.makeWebView()
        let second = TerminalPreviewWebView.makeWebView()
        XCTAssertTrue(first.configuration.websiteDataStore === second.configuration.websiteDataStore)
        XCTAssertFalse(first.configuration.websiteDataStore.isPersistent)

        let cookie = try XCTUnwrap(HTTPCookie(properties: [
            .name: "voicemux_test_csrf",
            .value: UUID().uuidString,
            .domain: "example.com",
            .path: "/",
        ]))
        await first.configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
        let seen = await second.configuration.websiteDataStore.httpCookieStore.allCookies()
        XCTAssertTrue(seen.contains { $0.name == cookie.name && $0.value == cookie.value })
        await first.configuration.websiteDataStore.httpCookieStore.deleteCookie(cookie)
    }

    /// A live preview keeps its own store: cookies ignore the port, so a forward's `127.0.0.1` cookies in the shared
    /// store would reach another server's page.
    func testALivePreviewDoesNotShareTheWebPreviewsStore() {
        let live = TerminalPreviewLiveWebView.makeWebView()
        XCTAssertFalse(live.configuration.websiteDataStore === TerminalPreviewWebsiteData.store)
        XCTAssertFalse(live.configuration.websiteDataStore.isPersistent)
    }
}
