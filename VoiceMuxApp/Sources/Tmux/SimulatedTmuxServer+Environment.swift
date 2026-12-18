#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// The simulated server a UI test's launch environment describes: its windows and options, then what it does, read
// a step for each area.
extension SimulatedTmuxServer {
    /// The server `VOICEMUX_UI_TEST_TMUX_WINDOWS` describes as JSON, for example
    /// `[{"id":0,"index":0,"name":"window-0","panes":[0,1]},{"id":1,"index":3,"name":"logs","panes":[4]}]`,
    /// with the options `VOICEMUX_UI_TEST_TMUX_OPTIONS` holds as a JSON object of names and values, for example
    /// `{"@voicemux-theme":"latte"}`. Options alone make a server of one window of one pane.
    init?(environment: [String: String]) {
        let options = environment["VOICEMUX_UI_TEST_TMUX_OPTIONS"].flatMap {
            try? JSONDecoder().decode([String: String].self, from: Data($0.utf8))
        }
        let windows = environment["VOICEMUX_UI_TEST_TMUX_WINDOWS"].flatMap {
            try? JSONDecoder().decode([Window].self, from: Data($0.utf8))
        } ?? (options == nil ? [] : [
            Window(id: 0, index: Self.launchBaseIndex(options), name: "window-0", panes: [0])
        ])
        guard !windows.isEmpty else { return nil }
        self.init(windows: windows)
        self.options = options ?? [:]
        readSession(environment)
        readConnection(environment)
        readOutput(environment)
        readPictures(environment)
        readPrograms(environment)
    }

    /// The `base-index` the launch's options give, for the one window options alone make: 0 unless they set it.
    private static func launchBaseIndex(_ options: [String: String]?) -> Int {
        options?["base-index"].flatMap { Int($0) } ?? 0
    }

    /// The panes' history, the zoom, the other clients and whether the windows follow this client's size.
    private mutating func readSession(_ environment: [String: String]) {
        scrollbackLines = environment["VOICEMUX_UI_TEST_TMUX_SCROLLBACK_LINES"].flatMap(Int.init) ?? 0
        zoomsMultipaneWindows = environment["VOICEMUX_UI_TEST_TMUX_ZOOM_BY_DEFAULT"] == "1"
        version = environment["VOICEMUX_UI_TEST_TMUX_VERSION"].flatMap { $0.isEmpty ? nil : $0 }
        let otherClients = environment["VOICEMUX_UI_TEST_TMUX_OTHER_CLIENTS"].flatMap(Int.init) ?? 0
        otherClientNames = (0..<max(0, otherClients)).map { "/dev/pts/\($0 + 1)" }
        // As tmux does for its only client; `VOICEMUX_UI_TEST_TMUX_FIXED_SIZE=1` holds the windows at their own
        // size whatever the client sends, as another client would.
        followsClientSize = environment["VOICEMUX_UI_TEST_TMUX_FIXED_SIZE"] != "1"
        failingCommands = Set((environment["VOICEMUX_UI_TEST_TMUX_FAIL"] ?? "").split(separator: ",").map(String.init))
        configReads = environment["VOICEMUX_UI_TEST_TMUX_CONFIG_READS_THAT_WORK"].flatMap(Int.init).map { ($0, 0) }
    }

    /// How the connection goes: its drops and aborts, what a reconnect finds, a session made elsewhere and the link.
    private mutating func readConnection(_ environment: [String: String]) {
        dropAfter = environment["VOICEMUX_UI_TEST_TMUX_DROP_AFTER"].flatMap(Double.init).map { .seconds($0) }
        abortAfter = environment["VOICEMUX_UI_TEST_TMUX_ABORT_AFTER"].flatMap(Double.init).map { .seconds($0) }
        linesPrintedWhileAway = environment["VOICEMUX_UI_TEST_TMUX_PRINT_DURING_DROP"].flatMap(Int.init) ?? 0
        if let name = environment["VOICEMUX_UI_TEST_TMUX_LATE_SESSION"], !name.isEmpty {
            let after = environment["VOICEMUX_UI_TEST_TMUX_LATE_SESSION_AFTER"].flatMap(Double.init) ?? 3
            lateSession = (name, .seconds(after))
        }
        disturbsAfterReconnect = environment["VOICEMUX_UI_TEST_TMUX_DISTURB_AFTER_RECONNECT"] == "1"
        historyComesLate = environment["VOICEMUX_UI_TEST_TMUX_LATE_HISTORY"] == "1"
        reconnectColumns = environment["VOICEMUX_UI_TEST_TMUX_RECONNECT_WIDTH"].flatMap(Int.init)
        if let returnAfter = environment["VOICEMUX_UI_TEST_TMUX_RECONNECT_RETURN_MS"].flatMap(Int.init) {
            reconnectSizeReturn = .milliseconds(returnAfter)
        }
        network = environment["VOICEMUX_UI_TEST_TMUX_NETWORK"].flatMap(SimulatedNetwork.init(list:))
    }

    /// What the panes print: their lines' width and end, the input they echo, a wrapped path and a recorded replay.
    private mutating func readOutput(_ environment: [String: String]) {
        lineWidth = environment["VOICEMUX_UI_TEST_TMUX_LINE_WIDTH"].flatMap(Int.init)
        lineEnd = environment["VOICEMUX_UI_TEST_TMUX_LINE_END"] ?? ""
        echoesInput = environment["VOICEMUX_UI_TEST_TMUX_ECHO"] == "1"
        wrappedPath = environment["VOICEMUX_UI_TEST_TMUX_WRAPPED_PATH"]
        wrapsPathItself = ["1", "bare"].contains(environment["VOICEMUX_UI_TEST_TMUX_WRAPS_PATH_ITSELF"])
        wrapsPathBare = environment["VOICEMUX_UI_TEST_TMUX_WRAPS_PATH_ITSELF"] == "bare"
        replay = environment["VOICEMUX_UI_TEST_TMUX_REPLAY"].map(Self.replayParts(atPath:)) ?? []
    }

    /// The picture the first pane shows, lost or uploaded, and the client size held while it's restored.
    private mutating func readPictures(_ environment: [String: String]) {
        lostPictureID = environment["VOICEMUX_UI_TEST_TMUX_LOST_PICTURE"].flatMap(UInt8.init)
        racesPictureRestore = environment["VOICEMUX_UI_TEST_TMUX_LOST_PICTURE_RACE"] == "1"
        lateClientSize = environment["VOICEMUX_UI_TEST_TMUX_LATE_CLIENT_SIZE"].flatMap(Double.init).map { .seconds($0) }
        if racesPictureRestore || lateClientSize != nil {
            clientSizeHold = environment["VOICEMUX_UI_TEST_TMUX_LATE_CLIENT_ROWS_ONLY"] == "1" ? .rows : .whole
        }
        if let picture = environment["VOICEMUX_UI_TEST_TMUX_PICTURE"].flatMap(UInt8.init) {
            lostPictureID = picture
            uploadsPicture = true
            uploadsTallPicture = environment["VOICEMUX_UI_TEST_TMUX_PICTURE_TALL"] == "1"
            interleavesPictureFrame = environment["VOICEMUX_UI_TEST_TMUX_PICTURE_INTERLEAVED"] == "1"
            pictureHeld = environment["VOICEMUX_UI_TEST_TMUX_PICTURE_HELD"].flatMap(Double.init).map { .seconds($0) }
        }
    }

    /// What runs in the panes: the key bindings, each pane's program and agent state, the shell's history bump and
    /// the redraws.
    private mutating func readPrograms(_ environment: [String: String]) {
        keys = SimulatedTmuxKeys(environment: environment)
        if let commands = Self.paneValues(environment["VOICEMUX_UI_TEST_TMUX_PANE_COMMANDS"]) {
            paneCommands = commands
        }
        if let states = Self.paneValues(environment["VOICEMUX_UI_TEST_TMUX_AGENT_STATES"]) {
            paneAgentStates = states
        }
        if let bump = environment["VOICEMUX_UI_TEST_SHELL_HISTORY_BUMP"], let colon = bump.firstIndex(of: ":"),
           let milliseconds = Int(bump[..<colon]) {
            historyBump = (.milliseconds(milliseconds), String(bump[bump.index(after: colon)...]))
        }
        if let list = environment["VOICEMUX_UI_TEST_TMUX_REDRAW"] {
            redraw = Redraw(
                list: list,
                reprintMilliseconds: environment["VOICEMUX_UI_TEST_TMUX_REPRINT_MS"].flatMap(Int.init)
            )
        }
    }

    /// A JSON object of pane ids and values, each id a number; keys that aren't are left out.
    private static func paneValues(_ json: String?) -> [UInt64: String]? {
        json.flatMap { try? JSONDecoder().decode([String: String].self, from: Data($0.utf8)) }.map { values in
            Dictionary(uniqueKeysWithValues: values.compactMap { key, value in UInt64(key).map { ($0, value) } })
        }
    }
}
#endif
