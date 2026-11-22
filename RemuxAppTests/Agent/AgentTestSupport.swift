import Foundation
@testable import Remux

extension AgentTranscriptItem {
    var plainText: String {
        switch self {
        case .user(_, let text), .agent(_, let text, _): return text
        case .tool(let record): return record.name
        }
    }
}

extension AgentScript {
    static func fixture(_ name: String) -> AgentScript {
        try! AgentScript.load(named: name, bundle: Bundle(for: AgentSession.self))
    }

    static var liveOnStart: AgentScript { fixture("live-on-start") }
    static var echo: AgentScript { fixture("echo") }
    static var failOnText: AgentScript { fixture("fail-on-text") }
    static func toolOnText(name: String) -> AgentScript { fixture("tool-on-text-\(name)") }
}

@MainActor
func makeSession(script: AgentScript) -> (AgentSession, ScriptedAgentTransport) {
    let transport = ScriptedAgentTransport(script: script)
    let session = AgentSession(transportFactory: { transport }, contextProvider: { [:] })
    return (session, transport)
}
