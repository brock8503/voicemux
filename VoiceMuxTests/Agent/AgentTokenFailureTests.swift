import Combine
import XCTest
@testable import VoiceMux

/// What a failed token request says, to the person and to the log: why, and never the token, address or secret.
@MainActor
final class AgentTokenFailureTests: XCTestCase {
    private let everyFailure: [AgentTokenFailure] = [
        .notHTTPS, .unreachable, .secretRefused(status: 401), .secretRefused(status: 403), .answered(status: 500),
        .redirected, .noToken, .noSignedURL
    ]

    func testAStatusNamesItsFailure() {
        XCTAssertEqual(AgentTokenFailure(status: 401), .secretRefused(status: 401))
        XCTAssertEqual(AgentTokenFailure(status: 403), .secretRefused(status: 403))
        XCTAssertEqual(AgentTokenFailure(status: 302), .redirected)
        XCTAssertEqual(AgentTokenFailure(status: 404), .answered(status: 404))
    }

    func testEachFailureSaysSomethingOfItsOwn() {
        let messages = everyFailure.map(\.message)
        XCTAssertEqual(Set(messages).count, messages.count)
        XCTAssertTrue(AgentTokenFailure.secretRefused(status: 401).message.contains("app secret"))
        XCTAssertTrue(AgentTokenFailure.answered(status: 500).message.contains("HTTP 500"))
    }

    func testAFailureIsNamedFromTheSDKsText() {
        for failure in everyFailure {
            let error = AgentConfigurationError.tokenRequestFailed(failure)
            let text = "Authentication failed: " + error.localizedDescription
            XCTAssertEqual(AgentTokenFailure.named(in: text), failure, text)
        }
        XCTAssertNil(AgentTokenFailure.named(in: "The agent couldn't be reached."))
        XCTAssertNil(AgentTokenFailure.named(in: "Server said HTTP 500 somewhere else."))
    }

    /// The setup call's failure line names the reason and the status, and none of the message's words.
    func testTheSetupCallLogsTheReasonAndNotTheMessage() {
        let updates = PassthroughSubject<VoiceSetupCall.Update, Never>()
        let call = VoiceSetupCall(updates: updates.eraseToAnyPublisher(), launch: {}, end: {})
        let store = VoiceMuxLogger.shared.store
        store.clear()
        let message = "Authentication failed: " + AgentTokenFailure.secretRefused(status: 403).message
        call.start()
        updates.send(.init(phase: .connecting, agentLines: 0))
        updates.send(.init(phase: .failed(message: message), agentLines: 0))
        call.start()
        updates.send(.init(phase: .connecting, agentLines: 0))
        updates.send(.init(phase: .failed(message: "The agent couldn't be reached."), agentLines: 0))
        store.flush()
        let log = store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
        let failed = log.split(separator: "\n").filter { $0.contains("setup.voice.call.failed") }
        XCTAssertEqual(failed.count, 2, log)
        XCTAssertTrue(failed[0].contains("reason=secretRefused") && failed[0].contains("status=403"), String(failed[0]))
        XCTAssertTrue(failed[1].contains("reason=other"), String(failed[1]))
        XCTAssertFalse(log.contains("app secret"))
        XCTAssertFalse(log.contains("reached"))
    }
}
