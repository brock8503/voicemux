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

    func testPaneTextAndSplitDirectionEncode() throws {
        XCTAssertEqual(
            try json(AgentPaneText(pane: "%3", text: "a/b", truncated: true)),
            #"{"pane":"%3","text":"a/b","truncated":true}"#
        )
        XCTAssertEqual(try json([AgentSplitDirection.right, .down]), #"["right","down"]"#)
    }
}
