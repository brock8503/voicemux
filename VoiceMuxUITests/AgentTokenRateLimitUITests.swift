import XCTest

/// A conversation the token endpoint refuses with 429 says the provider is limiting requests, in plain words.
final class AgentTokenRateLimitUITests: AgentUITestCase {
    func testARateLimitedTokenSaysSoPlainly() {
        launchWithAgentScript("token-rate-limited")
        openAgentDrawer()
        triggerScriptedText("limit")
        XCTAssertTrue(app.buttons["agent.drawer.voice"].waitForValue("ended", timeout: 5))

        let plain = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "limiting requests")).firstMatch
        let shown = plain.waitForExistence(timeout: 3)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "drawer after a 429"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertTrue(shown, "the 429 failure did not say the provider is limiting requests")
    }
}
