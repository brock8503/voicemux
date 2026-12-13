import XCTest
@testable import VoiceMux

/// Check-ins belong to the agent that went quiet: switching or removing it ends them, while the first read at
/// launch and a change to the same agent's other settings leave them be.
final class AgentChangeStopsCheckInTests: XCTestCase {
    private func agent(_ id: String, endpoint: String? = nil) -> AgentConfiguration {
        AgentConfiguration(agentID: id, tokenEndpoint: endpoint.flatMap(URL.init(string:)), voiceEnabled: true)
    }

    func testSwitchingOrRemovingTheAgentEndsCheckIns() {
        XCTAssertTrue(VoiceMuxRootModel.agentChangeEndsCheckIns(from: agent("first"), to: agent("second")))
        XCTAssertTrue(VoiceMuxRootModel.agentChangeEndsCheckIns(from: agent("first"), to: nil))
    }

    func testTheFirstReadAndTheSameAgentKeepThem() {
        XCTAssertFalse(VoiceMuxRootModel.agentChangeEndsCheckIns(from: nil, to: agent("first")))
        XCTAssertFalse(VoiceMuxRootModel.agentChangeEndsCheckIns(from: nil, to: nil))
        XCTAssertFalse(VoiceMuxRootModel.agentChangeEndsCheckIns(
            from: agent("first"), to: agent("first", endpoint: "https://example.test/token")
        ))
    }
}
