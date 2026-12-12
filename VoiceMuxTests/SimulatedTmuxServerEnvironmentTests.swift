import XCTest
@testable import VoiceMux

/// What `SimulatedTmuxServer(environment:)` reads from the UI tests' launch environment: every field it sets, for a
/// server with every variable set, one with none, and the rules between variables.
final class SimulatedTmuxServerEnvironmentTests: XCTestCase {
    private static let windows = #"[{"id":0,"index":0,"name":"window-0","panes":[0,1]},"#
        + #"{"id":1,"index":3,"name":"logs","panes":[4]}]"#

    private typealias BumpField = (after: Duration, command: String)?

    private func sorted<Key: Comparable, Value>(_ dictionary: [Key: Value]) -> String {
        dictionary.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
    }

    /// Every field the environment sets, as text.
    private func fields(_ server: SimulatedTmuxServer) -> [String: String] {
        var fields = connectionFields(server)
        fields.merge(outputFields(server)) { $1 }
        fields.merge(pictureFields(server)) { $1 }
        fields.merge(programFields(server)) { $1 }
        return fields
    }

    private func connectionFields(_ server: SimulatedTmuxServer) -> [String: String] {
        [
            "windows": server.windows.map { "\($0.id):\($0.index):\($0.name):\($0.panes):\($0.zoomed)" }
                .joined(separator: ","),
            "options": sorted(server.options),
            "scrollbackLines": "\(server.scrollbackLines)",
            "zoomsMultipaneWindows": "\(server.zoomsMultipaneWindows)",
            "otherClientNames": "\(server.otherClientNames)",
            "followsClientSize": "\(server.followsClientSize)",
            "dropAfter": "\(server.dropAfter as Any)",
            "abortAfter": "\(server.abortAfter as Any)",
            "linesPrintedWhileAway": "\(server.linesPrintedWhileAway)",
            "lateSession": "\(server.lateSession as Any)",
            "disturbsAfterReconnect": "\(server.disturbsAfterReconnect)",
            "historyComesLate": "\(server.historyComesLate)",
            "reconnectColumns": "\(server.reconnectColumns as Any)",
            "reconnectSizeReturn": "\(server.reconnectSizeReturn)",
            "network": "\(server.network as Any)"
        ]
    }

    private func outputFields(_ server: SimulatedTmuxServer) -> [String: String] {
        [
            "lineWidth": "\(server.lineWidth as Any)",
            "lineEnd": server.lineEnd,
            "echoesInput": "\(server.echoesInput)",
            "wrappedPath": "\(server.wrappedPath as Any)",
            "wrapsPathItself": "\(server.wrapsPathItself)",
            "wrapsPathBare": "\(server.wrapsPathBare)",
            "replay": "\(server.replay.count)"
        ]
    }

    private func pictureFields(_ server: SimulatedTmuxServer) -> [String: String] {
        [
            "lostPictureID": "\(server.lostPictureID as Any)",
            "racesPictureRestore": "\(server.racesPictureRestore)",
            "lateClientSize": "\(server.lateClientSize as Any)",
            "clientSizeHold": "\(server.clientSizeHold as Any)",
            "uploadsPicture": "\(server.uploadsPicture)",
            "uploadsTallPicture": "\(server.uploadsTallPicture)",
            "interleavesPictureFrame": "\(server.interleavesPictureFrame)"
        ]
    }

    private func programFields(_ server: SimulatedTmuxServer) -> [String: String] {
        [
            "keys": sorted(server.keys.options) + "|" + server.keys.prefixTable,
            "paneCommands": sorted(server.paneCommands),
            "paneAgentStates": sorted(server.paneAgentStates),
            "historyBump": "\(server.historyBump as Any)",
            "redraw": "\(server.redraw)"
        ]
    }

    private func server(_ environment: [String: String]) throws -> SimulatedTmuxServer {
        try XCTUnwrap(SimulatedTmuxServer(environment: environment))
    }

    /// The fields of a server of `windows` alone, with `changes` made.
    private func expected(_ changes: [String: String] = [:]) throws -> [String: String] {
        try fields(server(["VOICEMUX_UI_TEST_TMUX_WINDOWS": Self.windows])).merging(changes) { $1 }
    }

    private func assertReads(
        _ environment: [String: String], _ changes: [String: String], file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let actual = try fields(server(["VOICEMUX_UI_TEST_TMUX_WINDOWS": Self.windows].merging(environment) { $1 }))
        let wanted = try expected(changes)
        for key in wanted.keys.sorted() where actual[key] != wanted[key] {
            XCTFail("\(key): \(actual[key] ?? "none") is not \(wanted[key] ?? "none")", file: file, line: line)
        }
    }

    func testNeitherWindowsNorOptionsIsNoServer() {
        XCTAssertNil(SimulatedTmuxServer(environment: [:]))
        XCTAssertNil(SimulatedTmuxServer(environment: ["VOICEMUX_UI_TEST_TMUX_WINDOWS": "[]"]))
        XCTAssertNil(SimulatedTmuxServer(environment: ["VOICEMUX_UI_TEST_TMUX_WINDOWS": "not json"]))
    }

    func testOptionsAloneMakeOneWindowOfOnePane() throws {
        let tmux = try server(["VOICEMUX_UI_TEST_TMUX_OPTIONS": #"{"@voicemux-theme":"latte"}"#])
        XCTAssertEqual(fields(tmux)["windows"], "0:0:window-0:[0]:false")
        XCTAssertEqual(tmux.options, ["@voicemux-theme": "latte"])
    }

    func testWindowsAloneTakeTheDefaults() throws {
        let defaults = try expected()
        let wanted = [
            "windows": "0:0:window-0:[0, 1]:false,1:3:logs:[4]:false", "options": "", "scrollbackLines": "0",
            "zoomsMultipaneWindows": "false", "otherClientNames": "[]", "followsClientSize": "true",
            "dropAfter": "nil", "abortAfter": "nil", "linesPrintedWhileAway": "0", "lateSession": "nil",
            "disturbsAfterReconnect": "false", "historyComesLate": "false", "reconnectColumns": "nil",
            "reconnectSizeReturn": "\(Duration.milliseconds(600))", "network": "nil", "lineWidth": "nil",
            "lineEnd": "", "echoesInput": "false", "wrappedPath": "nil", "wrapsPathItself": "false",
            "wrapsPathBare": "false", "replay": "0", "lostPictureID": "nil", "racesPictureRestore": "false",
            "lateClientSize": "nil", "clientSizeHold": "nil", "uploadsPicture": "false",
            "uploadsTallPicture": "false", "interleavesPictureFrame": "false", "paneCommands": "",
            "paneAgentStates": "", "historyBump": "nil", "redraw": "\(SimulatedTmuxServer.Redraw())"
        ]
        for (key, value) in wanted { XCTAssertEqual(defaults[key], value, key) }
        XCTAssertEqual(defaults["keys"], sorted(SimulatedTmuxKeys.defaults.options) + "|"
            + SimulatedTmuxKeys.defaults.prefixTable)
    }

    func testTheSessionAndConnectionVariables() throws {
        try assertReads([
            "VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES": "40", "VOICEMUX_UI_TEST_TMUX_ZOOM_BY_DEFAULT": "1",
            "VOICEMUX_UI_TEST_TMUX_OTHER_CLIENTS": "2", "VOICEMUX_UI_TEST_TMUX_FIXED_SIZE": "1",
            "VOICEMUX_UI_TEST_TMUX_DROP_AFTER": "10", "VOICEMUX_UI_TEST_TMUX_ABORT_AFTER": "2.5",
            "VOICEMUX_UI_TEST_TMUX_PRINT_DURING_DROP": "7", "VOICEMUX_UI_TEST_TMUX_LATE_SESSION": "other",
            "VOICEMUX_UI_TEST_TMUX_LATE_SESSION_AFTER": "1.5", "VOICEMUX_UI_TEST_TMUX_DISTURB_AFTER_RECONNECT": "1",
            "VOICEMUX_UI_TEST_TMUX_LATE_HISTORY": "1", "VOICEMUX_UI_TEST_TMUX_RECONNECT_WIDTH": "166",
            "VOICEMUX_UI_TEST_TMUX_RECONNECT_RETURN_MS": "900",
            "VOICEMUX_UI_TEST_TMUX_NETWORK": "seed=7,latency=50-400"
        ], [
            "scrollbackLines": "40", "zoomsMultipaneWindows": "true",
            "otherClientNames": #"["/dev/pts/1", "/dev/pts/2"]"#,
            "followsClientSize": "false", "dropAfter": "\(Duration.seconds(10) as Duration?)",
            "abortAfter": "\(Duration.seconds(2.5) as Duration?)", "linesPrintedWhileAway": "7",
            "lateSession": "\((name: "other", after: Duration.seconds(1.5)) as (name: String, after: Duration)?)",
            "disturbsAfterReconnect": "true", "historyComesLate": "true", "reconnectColumns": "Optional(166)",
            "reconnectSizeReturn": "\(Duration.milliseconds(900))",
            "network": "\(SimulatedNetwork(list: "seed=7,latency=50-400") as Any)"
        ])
    }

    func testTheOutputAndPictureVariables() throws {
        try assertReads([
            "VOICEMUX_UI_TEST_TMUX_LINE_WIDTH": "120", "VOICEMUX_UI_TEST_TMUX_LINE_END": "$",
            "VOICEMUX_UI_TEST_TMUX_ECHO": "1", "VOICEMUX_UI_TEST_TMUX_WRAPPED_PATH": "/a/b",
            "VOICEMUX_UI_TEST_TMUX_WRAPS_PATH_ITSELF": "1", "VOICEMUX_UI_TEST_TMUX_REPLAY": "/nonexistent/replay",
            "VOICEMUX_UI_TEST_TMUX_LOST_PICTURE": "23", "VOICEMUX_UI_TEST_TMUX_LOST_PICTURE_RACE": "1",
            "VOICEMUX_UI_TEST_TMUX_LATE_CLIENT_SIZE": "2"
        ], [
            "lineWidth": "Optional(120)", "lineEnd": "$", "echoesInput": "true", "wrappedPath": #"Optional("/a/b")"#,
            "wrapsPathItself": "true", "lostPictureID": "Optional(23)", "racesPictureRestore": "true",
            "lateClientSize": "\(Duration.seconds(2) as Duration?)",
            "clientSizeHold": "\(SimulatedTmuxServer.ClientSizeHold.whole as SimulatedTmuxServer.ClientSizeHold?)"
        ])
    }

    func testAnUploadedPictureTakesTheLostPicturesPlace() throws {
        try assertReads([
            "VOICEMUX_UI_TEST_TMUX_LOST_PICTURE": "23", "VOICEMUX_UI_TEST_TMUX_PICTURE": "40",
            "VOICEMUX_UI_TEST_TMUX_PICTURE_TALL": "1", "VOICEMUX_UI_TEST_TMUX_PICTURE_INTERLEAVED": "1"
        ], [
            "lostPictureID": "Optional(40)", "uploadsPicture": "true", "uploadsTallPicture": "true",
            "interleavesPictureFrame": "true"
        ])
        try assertReads(["VOICEMUX_UI_TEST_TMUX_PICTURE": "300", "VOICEMUX_UI_TEST_TMUX_PICTURE_TALL": "1"], [:])
    }

    func testTheProgramVariables() throws {
        try assertReads([
            "VOICEMUX_UI_TEST_TMUX_PANE_COMMANDS": #"{"1":"vim","x":"top","4":"htop"}"#,
            "VOICEMUX_UI_TEST_TMUX_AGENT_STATES": #"{"0":"working","y":"idle"}"#,
            "VOICEMUX_UI_TEST_SHELL_HISTORY_BUMP": "1500:ls -la",
            "VOICEMUX_UI_TEST_TMUX_REDRAW": "sync,appends=4", "VOICEMUX_UI_TEST_TMUX_REPRINT_MS": "700"
        ], [
            "paneCommands": "1=vim,4=htop", "paneAgentStates": "0=working",
            "historyBump": "\((after: Duration.milliseconds(1500), command: "ls -la") as BumpField)",
            "redraw": "\(SimulatedTmuxServer.Redraw(list: "sync,appends=4", reprintMilliseconds: 700))"
        ])
    }

    func testRulesBetweenVariables() throws {
        // Clients below none are none; a late session needs a name and waits 3 s without its own delay.
        try assertReads(["VOICEMUX_UI_TEST_TMUX_OTHER_CLIENTS": "-2"], [:])
        try assertReads([
            "VOICEMUX_UI_TEST_TMUX_LATE_SESSION": "", "VOICEMUX_UI_TEST_TMUX_LATE_SESSION_AFTER": "1"
        ], [:])
        try assertReads(["VOICEMUX_UI_TEST_TMUX_LATE_SESSION": "late"], [
            "lateSession": "\((name: "late", after: Duration.seconds(3)) as (name: String, after: Duration)?)"
        ])
        // "bare" wraps the path both ways; rows only holds the rows, and only with a late size or a race.
        try assertReads(["VOICEMUX_UI_TEST_TMUX_WRAPS_PATH_ITSELF": "bare"], [
            "wrapsPathItself": "true", "wrapsPathBare": "true"
        ])
        try assertReads(["VOICEMUX_UI_TEST_TMUX_LATE_CLIENT_ROWS_ONLY": "1"], [:])
        try assertReads([
            "VOICEMUX_UI_TEST_TMUX_LOST_PICTURE_RACE": "1", "VOICEMUX_UI_TEST_TMUX_LATE_CLIENT_ROWS_ONLY": "1"
        ], [
            "racesPictureRestore": "true",
            "clientSizeHold": "\(SimulatedTmuxServer.ClientSizeHold.rows as SimulatedTmuxServer.ClientSizeHold?)"
        ])
        // A bump needs its milliseconds and a colon; a reprint pacing needs a redraw list.
        try assertReads(["VOICEMUX_UI_TEST_SHELL_HISTORY_BUMP": "ls"], [:])
        try assertReads(["VOICEMUX_UI_TEST_SHELL_HISTORY_BUMP": "soon:ls"], [:])
        try assertReads(["VOICEMUX_UI_TEST_TMUX_REPRINT_MS": "700"], [:])
        try assertReads(["VOICEMUX_UI_TEST_TMUX_REDRAW": ""], [:])
    }
}
