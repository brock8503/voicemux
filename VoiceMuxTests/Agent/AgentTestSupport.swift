import Foundation
import XCTest
@testable import VoiceMux

extension AgentTranscriptItem {
    var plainText: String {
        switch self {
        case .user(_, let text), .agent(_, let text, _), .divider(_, let text): return text
        case .tool(let record): return record.name
        }
    }
}

extension AgentScript {
    /// The script in the test bundle's fixture `name`. One that won't load fails the test that asked for it,
    /// which then runs an empty script, rather than stopping the whole suite.
    static func fixture(_ name: String) -> AgentScript {
        do {
            return try AgentScript.load(named: name, bundle: Bundle(for: AgentSession.self))
        } catch {
            XCTFail("the fixture \(name) doesn't load: \(error)")
            return AgentScript(steps: [])
        }
    }

    static var liveOnStart: AgentScript { fixture("live-on-start") }
    static var echo: AgentScript { fixture("echo") }
    static var failOnText: AgentScript { fixture("fail-on-text") }
    static func toolOnText(name: String) -> AgentScript { fixture("tool-on-text-\(name)") }
}

/// The style instruction every conversation is told first once live, for tests that list what a transport was told.
let agentStyle = AgentStyleInstruction.text

@MainActor
func makeSession(script: AgentScript) -> (AgentSession, ScriptedAgentTransport) {
    let transport = ScriptedAgentTransport(script: script)
    let session = AgentSession(transportFactory: { transport }, contextProvider: { [:] })
    return (session, transport)
}

/// Holds every caller of `wait()` until `open()`, so a test can freeze a transport call mid-flight.
@MainActor final class AgentTestGate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    private(set) var arrivals = 0

    func wait() async {
        guard !isOpen else { return }
        arrivals += 1
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters = []
        pending.forEach { $0.resume() }
    }

    /// Whether `count` callers have reached the gate within five seconds, which a loaded serial run of the full
    /// suite can take; a gate reached sooner returns at once.
    func reached(_ count: Int = 1) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while arrivals < count, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(2))
        }
        return arrivals >= count
    }
}

/// Launches `session` and waits for its script's `.live`, which comes through the transport's events task a moment
/// later: text sent before then is kept unsent, so the script never answers it.
@MainActor
func launchLive(
    _ session: AgentSession, mode: AgentMode = .text, file: StaticString = #filePath, line: UInt = #line
) async {
    await session.launch(mode: mode)
    let live = await agentWaitUntil { session.phase == .live }
    XCTAssertTrue(live, "\(session.phase)", file: file, line: line)
}

/// Polls `condition` on the main actor for up to five seconds, which a loaded serial run of the full suite can take;
/// a condition that holds sooner returns at once. No test waits on one expected never to hold.
@MainActor
func agentWaitUntil(_ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while !condition(), ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(2))
    }
    return condition()
}

/// `object` as JSON with sorted keys. One that won't serialize fails the test, which goes on with an empty object.
func jsonText(_ object: [String: Any]) -> String {
    do {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        if let text = String(bytes: data, encoding: .utf8) { return text }
        XCTFail("JSON that isn't UTF-8")
    } catch {
        XCTFail("not JSON: \(error)")
    }
    return "{}"
}
