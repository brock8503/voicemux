import XCTest

/// A server on the home network is reached over the local network, which iOS asks about first: the app says why.
final class LocalNetworkUsageTests: XCTestCase {
    func testTheAppSaysWhyItUsesTheLocalNetwork() {
        let usage = Bundle.main.object(forInfoDictionaryKey: "NSLocalNetworkUsageDescription") as? String
        XCTAssertEqual(usage, "VoiceMux connects over SSH to tmux servers on your local network.")
    }
}
