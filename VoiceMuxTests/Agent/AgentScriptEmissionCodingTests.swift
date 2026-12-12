import XCTest

@testable import VoiceMux

/// How a scripted agent's emissions read from, and write to, a script's JSON.
final class AgentScriptEmissionCodingTests: XCTestCase {
    private func decode(_ json: String) throws -> AgentScript.Emission {
        try JSONDecoder().decode(AgentScript.Emission.self, from: Data(json.utf8))
    }

    func testEachEmissionReadsFromItsJSON() throws {
        let cases: [(String, AgentScript.Emission)] = [
            (#"{"type":"phase","phase":"idle"}"#, .phase(.idle)),
            (#"{"type":"phase","phase":"connecting"}"#, .phase(.connecting)),
            (#"{"type":"phase","phase":"live"}"#, .phase(.live)),
            (#"{"type":"phase","phase":"ended"}"#, .phase(.ended(reason: nil))),
            (#"{"type":"phase","phase":"ended","message":"bye"}"#, .phase(.ended(reason: "bye"))),
            (#"{"type":"phase","phase":"failed"}"#, .phase(.failed(message: "Failed"))),
            (#"{"type":"phase","phase":"failed","message":"no"}"#, .phase(.failed(message: "no"))),
            (#"{"type":"activity","activity":"listening"}"#, .activity(.listening)),
            (#"{"type":"activity","activity":"thinking"}"#, .activity(.thinking)),
            (#"{"type":"activity","activity":"speaking"}"#, .activity(.speaking)),
            (#"{"type":"agent","text":"hi"}"#, .agent(text: "hi", final: true)),
            (#"{"type":"agent","text":"hi","final":false}"#, .agent(text: "hi", final: false)),
            (#"{"type":"user","text":"yo"}"#, .user(text: "yo")),
            (#"{"type":"user","text":"yo","final":false}"#, .user(text: "yo", final: false)),
            (#"{"type":"toolCall","id":"t1","name":"read_pane"}"#,
             .toolCall(id: "t1", name: "read_pane", arguments: .object([:]))),
            (#"{"type":"toolCall","id":"t1","name":"read_pane","arguments":{"pane":"%1"}}"#,
             .toolCall(id: "t1", name: "read_pane", arguments: .object(["pane": .string("%1")]))),
            (#"{"type":"audioLevel","level":0.5}"#, .audioLevel(0.5)),
            (#"{"type":"mcpApproval","id":"m1","name":"t"}"#,
             .mcpApproval(id: "m1", name: "t", arguments: .object([:]))),
            (#"{"type":"delay","ms":250}"#, .delay(milliseconds: 250)),
            (#"{"type":"interruption"}"#, .interruption),
            (#"{"type":"speech","text":"hi","ms":60}"#, .speech(text: "hi", msPerCharacter: 60)),
            (#"{"type":"cutIn"}"#, .cutIn)
        ]
        for (json, emission) in cases {
            XCTAssertEqual(try decode(json), emission, json)
            let encoded = try JSONEncoder().encode(emission)
            XCTAssertEqual(try JSONDecoder().decode(AgentScript.Emission.self, from: encoded), emission, json)
        }
    }

    func testUnknownNamesAreRefused() {
        for json in [#"{"type":"phase","phase":"asleep"}"#, #"{"type":"activity","activity":"humming"}"#,
                     #"{"type":"wave"}"#, #"{"type":"phase"}"#, #"{"type":"agent"}"#] {
            XCTAssertThrowsError(try decode(json), json)
        }
    }
}
