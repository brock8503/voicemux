import Foundation

/// Whether a pane the screen shows is on its alternate screen (a full-screen program such as vim), for the tall
/// screen's size (`TmuxClientSizePolicy.focusedPaneOnAlternateScreen`).
///
/// The fork reports no alternate screen flag yet (F4), so this follows two signals. A pane surface's scroll route
/// comes first: `altScreenCursor` is only ever the alternate screen, so it counts at once. `viewport` is usually the
/// primary screen, but Ghostty reports it on the alternate screen too when the program turned off DECSET 1007 or
/// asked for mouse events that mouse reporting doesn't send, and `mouseReport` can be either; neither changes the
/// pane's flag by itself. Each route change and each change of the shown window or its panes then asks tmux
/// (`list-panes -F '#{pane_id} #{alternate_on}'`), whose answer is the truth; only the newest question's answer
/// counts, so a stale reply never overrides a newer route.
///
/// In a window shown whole (unzoomed), any of its panes on the alternate screen counts; a zoomed window shows only
/// its active pane.
@MainActor
final class TmuxAlternateScreenMonitor {
    /// The `list-panes` format: each pane's id and its `alternate_on` flag.
    nonisolated static let format = "#{pane_id} #{alternate_on}"

    /// The question for the panes of `windowID`.
    nonisolated static func command(windowID: TmuxWindowID) -> String {
        "list-panes -t @\(windowID.rawValue) -F '\(format)'"
    }

    /// Each pane's flag from tmux's answer to `command`; nil when a line isn't `%<id> <0|1>`.
    nonisolated static func parse(_ reply: String) -> [TmuxPaneID: Bool]? {
        var flags: [TmuxPaneID: Bool] = [:]
        for line in reply.split(whereSeparator: \.isNewline) {
            let words = line.split(separator: " ")
            guard words.count == 2, words[0].first == "%", let id = UInt64(words[0].dropFirst()) else { return nil }
            switch words[1] {
            case "1": flags[TmuxPaneID(id)] = true
            case "0": flags[TmuxPaneID(id)] = false
            default: return nil
            }
        }
        return flags
    }

    /// The shown window, and the panes it shows: all of them unzoomed, only the active one zoomed.
    nonisolated static func shownPanes(
        in topology: TmuxSessionController.TopologySnapshot?
    ) -> (windowID: TmuxWindowID, paneIDs: Set<TmuxPaneID>)? {
        guard let topology, let windowID = topology.activeWindowID,
              let window = topology.windows.first(where: { $0.id == windowID })
        else { return nil }
        let panes = topology.panes.filter { $0.windowID == windowID }.map(\.id)
        if window.zoomed, let active = window.activePaneID { return (windowID, [active]) }
        return (windowID, Set(panes))
    }

    /// Asks tmux one command and returns its reply.
    var run: @MainActor (String) async throws -> String
    /// A shown pane went to or left its alternate screen.
    var onChange: (@MainActor () -> Void)?
    /// The panes known to be on their alternate screen changed: `alternatePaneIDs`.
    var onPanesChange: (@MainActor () -> Void)?
    /// tmux answered for the shown window's panes: each one's flag, as tmux has it.
    var onAnswer: (@MainActor ([TmuxPaneID: Bool]) -> Void)?

    /// The panes known to be on their alternate screen.
    var alternatePaneIDs: Set<TmuxPaneID> { alternatePanes }

    /// Whether a pane the screen shows is on its alternate screen.
    private(set) var isShownPaneOnAlternateScreen = false

    /// Whether the shown window's active pane (the only one a zoomed window shows) is on its alternate screen: the
    /// pane whose rows the client size gives a full-screen program. In a split, a program in another pane leaves
    /// the size alone, so the keyboard doesn't reflow the shell beside it.
    var isActivePaneOnAlternateScreen: Bool {
        guard let active = shownActivePaneID else { return isShownPaneOnAlternateScreen }
        return alternatePanes.contains(active)
    }
    private var alternatePanes: Set<TmuxPaneID> = [] {
        didSet { if alternatePanes != oldValue { onPanesChange?() } }
    }
    private var shown: (windowID: TmuxWindowID, paneIDs: Set<TmuxPaneID>)?
    private var shownActivePaneID: TmuxPaneID?
    /// Counts the questions asked; an answer to an older one is dropped.
    private var generation = 0
    private var isStopped = false

    init(run: @escaping @MainActor (String) async throws -> String) {
        self.run = run
    }

    /// The topology changed: a new shown window, its active pane (`%window-pane-changed`), or panes that come, go
    /// or zoom, asks tmux again. A layout change alone, as each resize makes, asks nothing. Each pane keeps its last
    /// known flag until tmux's answer replaces it, a newly shown window's too: dropping vim's flag for the round trip
    /// spent its saved scroll place and slid it. Only a pane that closed loses its flag at once.
    func update(topology: TmuxSessionController.TopologySnapshot?) {
        let next = Self.shownPanes(in: topology)
        let activePaneID = topology?.windows.first { $0.id == next?.windowID }?.activePaneID
        guard next?.windowID != shown?.windowID || next?.paneIDs != shown?.paneIDs
            || activePaneID != shownActivePaneID
        else { return }
        shown = next
        shownActivePaneID = activePaneID
        alternatePanes.formIntersection(topology.map { Set($0.panes.map(\.id)) } ?? [])
        reevaluate()
        ask()
    }

    /// A pane surface's scroll route changed: the alternate screen's own route takes effect at once, and tmux is
    /// asked to be sure. Going to `viewport` leaves the flag for tmux's answer, as a program can leave that route
    /// without leaving its alternate screen.
    func noteRoute(_ route: GhosttySurfaceScrollRoute, of paneID: TmuxPaneID) {
        if route == .altScreenCursor { alternatePanes.insert(paneID) }
        reevaluate()
        ask()
    }

    /// tmux paused a pane and dropped its output, which may have left or entered the alternate screen: tmux is asked
    /// again.
    func panePaused() {
        ask()
    }

    /// Nothing is asked or reported after this.
    func stop() {
        isStopped = true
        generation += 1
    }

    /// Takes tmux's `reply` to the question numbered `asked`, as `ask` does once it comes.
    func receive(_ reply: String, asked: Int) {
        guard !isStopped, asked == generation else { return }
        guard let flags = Self.parse(reply) else {
            VoiceMuxLog.warning(.tmux, "alternateScreen.unparsed", [
                "lines": reply.split(whereSeparator: \.isNewline).count,
                "bytes": reply.utf8.count,
            ])
            return
        }
        for (paneID, isAlternate) in flags {
            if isAlternate { alternatePanes.insert(paneID) } else { alternatePanes.remove(paneID) }
        }
        reevaluate()
        onAnswer?(flags)
    }

    /// Asks tmux for the shown window's flags. A question that fails is asked once more while it is still the
    /// newest, so a lost answer can't leave a pane's flag as a route set it (the shell at vim's rows).
    private func ask(isRetry: Bool = false) {
        guard !isStopped, let windowID = shown?.windowID else { return }
        generation += 1
        let asked = generation
        let command = Self.command(windowID: windowID)
        let run = run
        Task { [weak self] in
            do {
                let reply = try await run(command)
                self?.receive(reply, asked: asked)
            } catch is CancellationError {
            } catch {
                // A disconnect fails the question in flight; once stopped that is no failure.
                guard let self, !self.isStopped else { return }
                VoiceMuxLog.warning(.tmux, "alternateScreen.queryFailed", [
                    "window": windowID.rawValue, "retry": isRetry ? 1 : 0,
                ])
                if !isRetry, asked == self.generation { self.ask(isRetry: true) }
            }
        }
    }

    private func reevaluate() {
        let now = !(shown?.paneIDs ?? []).isDisjoint(with: alternatePanes)
        guard now != isShownPaneOnAlternateScreen else { return }
        isShownPaneOnAlternateScreen = now
        VoiceMuxLog.info(.tmux, "alternateScreen.changed", ["alt": now ? 1 : 0])
        onChange?()
    }
}
