import XCTest
@testable import VoiceMux

/// A 429 from the token endpoint says in plain words that requests are being limited and when to try again,
/// rather than naming the status code.
final class AgentTokenRateLimitTests: XCTestCase {
    func testA429IsRateLimitedWithAPlainMessage() {
        let failure = AgentTokenFailure(status: 429)
        XCTAssertEqual(failure, .rateLimited)
        XCTAssertEqual(failure.message, "The agent's provider is limiting requests right now. Try again in a minute.")
        XCTAssertEqual(failure.status, 429)
        XCTAssertEqual(failure.logReason, "rateLimited")
    }

    func testTheSDKsTextNamesItAgain() {
        let error = AgentConfigurationError.tokenRequestFailed(.rateLimited)
        let text = "Authentication failed: " + error.localizedDescription
        XCTAssertEqual(AgentTokenFailure.named(in: text), .rateLimited)
    }

    func testOtherStatusesStillNameTheirCode() {
        XCTAssertEqual(AgentTokenFailure(status: 503), .answered(status: 503))
    }
}
