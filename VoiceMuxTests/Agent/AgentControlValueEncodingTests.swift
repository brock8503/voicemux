import XCTest
@testable import VoiceMux

final class AgentControlValueEncodingTests: XCTestCase {
    private func json<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    func testHomeScreenEncodesDiscriminator() throws {
        XCTAssertEqual(try json(AgentScreenState.home), #"{"screen":"home"}"#)
    }

    func testTerminalScreenEncodesDiscriminatorAndOmitsNilFields() throws {
        let state = AgentTerminalState(
            server: "mac-mini", session: "work", backend: .herdr,
            windows: [AgentWindowSummary(id: "w1", index: nil, name: "main", active: true)],
            focusedWindow: nil, focusedPane: nil,
            panes: [AgentPaneSummary(id: "p1", window: "w1", command: nil, path: nil, active: false)]
        )
        XCTAssertEqual(
            try json(AgentScreenState.terminal(state)),
            #"{"backend":"herdr","panes":[{"active":false,"id":"p1","window":"w1"}],"screen":"terminal","server":"mac-mini","session":"work","windows":[{"active":true,"id":"w1","name":"main"}]}"#
        )
    }

    func testPaneTextAndSplitDirectionEncode() throws {
        XCTAssertEqual(
            try json(AgentPaneText(pane: "%3", text: "a/b", truncated: true)),
            #"{"pane":"%3","text":"a/b","truncated":true}"#
        )
        XCTAssertEqual(try json([AgentSplitDirection.right, .down]), #"["right","down"]"#)
    }
}
