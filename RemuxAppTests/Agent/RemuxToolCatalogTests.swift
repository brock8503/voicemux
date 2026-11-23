import XCTest
@testable import Remux

final class RemuxToolCatalogTests: XCTestCase {
    private let expectedTiers: [String: AgentToolTier] = [
        "list_servers": .read, "list_sessions": .read, "get_screen_state": .read,
        "read_pane": .read, "list_agents": .read, "get_settings": .read,
        "open_session": .navigate, "switch_session": .navigate, "focus_window": .navigate,
        "focus_pane": .navigate, "zoom_pane": .navigate, "go_home": .navigate,
        "open_herdr_workspace": .navigate,
        "type_text": .act, "send_keys": .act, "run_command": .act, "new_window": .act,
        "split_pane": .act, "rename_window": .act, "run_shortcut": .act, "update_settings": .act,
        "close_pane": .destructive, "close_window": .destructive, "kill_session": .destructive,
        "disconnect": .destructive, "tmux": .destructive,
    ]

    func testCatalogHasExactly26ToolsWithFullControl() {
        XCTAssertEqual(RemuxToolCatalog.all(fullControl: true).count, 26)
    }

    func testTmuxToolHiddenWithoutFullControl() {
        let names = RemuxToolCatalog.all(fullControl: false).map(\.name)
        XCTAssertEqual(names.count, 25)
        XCTAssertFalse(names.contains("tmux"))
    }

    func testNamesAreUniqueSnakeCase() {
        let names = RemuxToolCatalog.all(fullControl: true).map(\.name)
        XCTAssertEqual(Set(names).count, names.count)
        for name in names {
            XCTAssertNotNil(name.range(of: "^[a-z]+(_[a-z]+)*$", options: .regularExpression), name)
        }
    }

    func testTiersMatchTable() {
        let actual = Dictionary(uniqueKeysWithValues: RemuxToolCatalog.all(fullControl: true).map { ($0.name, $0.tier) })
        XCTAssertEqual(actual, expectedTiers)
        let tmuxOnly = Set(RemuxToolCatalog.all(fullControl: true).filter(\.tmuxOnly).map(\.name))
        XCTAssertEqual(tmuxOnly, ["kill_session", "tmux"])
    }

    func testEveryObjectSchemaListsOnlyExistingRequiredKeys() {
        for tool in RemuxToolCatalog.all(fullControl: true) {
            guard case .object(let properties, let required, _) = tool.parameters else {
                return XCTFail("\(tool.name) parameters must be an object")
            }
            for key in required { XCTAssertNotNil(properties[key], "\(tool.name).\(key)") }
            XCTAssertFalse(tool.description.isEmpty)
        }
    }

    func testUpdateSettingsThemeEnumComesFromTerminalTheme() throws {
        let tool = try XCTUnwrap(RemuxToolCatalog.all(fullControl: true).first { $0.name == "update_settings" })
        guard case .object(let properties, _, _) = tool.parameters,
              case .string(_, let values)? = properties["theme"] else { return XCTFail("theme schema") }
        XCTAssertEqual(values, TerminalTheme.allCases.map(\.rawValue))
    }

    func testArgumentsRejectWrongType() throws {
        let args = try AgentToolArguments(Data(#"{"lines":"40"}"#.utf8))
        XCTAssertThrowsError(try args.int("lines", default: 60)) { error in
            XCTAssertEqual(error as? AgentToolArgumentError, .wrongType("lines", expected: "integer"))
            XCTAssertEqual(error.localizedDescription, "lines must be an integer.")
        }
    }

    func testArgumentsDecoding() throws {
        let args = try AgentToolArguments(Data(#"{"lines":40.0,"text":"hi","flag":true,"keys":["C-c","Enter"]}"#.utf8))
        XCTAssertEqual(try args.int("lines", default: 60), 40)
        XCTAssertEqual(try args.int("absent", default: 7), 7)
        XCTAssertEqual(try args.string("text"), "hi")
        XCTAssertEqual(try args.bool("flag", default: false), true)
        XCTAssertEqual(try args.strings("keys"), ["C-c", "Enter"])
        XCTAssertEqual(args.optionalString("text"), "hi")
        XCTAssertNil(args.optionalString("nope"))
        XCTAssertThrowsError(try args.string("nope")) { XCTAssertEqual($0.localizedDescription, "nope is required.") }
        XCTAssertThrowsError(try args.int("absent", default: nil)) { XCTAssertEqual($0 as? AgentToolArgumentError, .missing("absent")) }
        let empty = try AgentToolArguments(Data())
        XCTAssertEqual(try empty.int("x", default: 1), 1)
    }

    func testSchemaEncodesAsJSONSchema() throws {
        let schema = JSONSchema.object(properties: ["n": .integer(description: "d", minimum: 1, maximum: 5)], required: ["n"])
        let data = try JSONEncoder().encode(schema)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["type"] as? String, "object")
        XCTAssertEqual(json["required"] as? [String], ["n"])
        let n = try XCTUnwrap((json["properties"] as? [String: Any])?["n"] as? [String: Any])
        XCTAssertEqual(n["type"] as? String, "integer")
        XCTAssertEqual(n["minimum"] as? Int, 1)
        XCTAssertEqual(n["maximum"] as? Int, 5)
    }
}
