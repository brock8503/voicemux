import Foundation
import GhosttyKit
import OSLog

extension TmuxSessionController {
    /// A new window, called `name` when given. False, with nothing sent, for a name that isn't a
    /// valid window name (`isValidWindowName`).
    @discardableResult
    func requestNewWindow(name: String? = nil) -> Bool {
        if let name, !Self.isValidWindowName(name) { return false }
        let command = name.map { "new-window -n \(Self.literalName($0))" } ?? "new-window"
        queue.async { [self] in
            _ = admitActiveViewportClaimIfNeeded()
            enqueueOnWriter(command: command, request: .newWindow)
        }
        return true
    }

    /// A window name tmux takes as one line: not empty, no control characters.
    static func isValidWindowName(_ name: String) -> Bool {
        !name.isEmpty && !name.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    /// Renames `windowID`. False, with nothing sent, for a name that can't be one tmux word on one line.
    @discardableResult
    func requestRenameWindow(windowID: TmuxWindowID, name: String) -> Bool {
        guard Self.isValidWindowName(name) else { return false }
        // `--`: tmux reads flags after taking the quotes away, so a name starting with `-` would be one.
        let command = "rename-window -t @\(windowID.rawValue) -- \(Self.literalName(name))"
        queue.async { [self] in
            enqueueOnWriter(command: command, request: .renameWindow)
        }
        return true
    }

    /// Moves `paneID` beside `besidePaneID`, joining that pane's window. `-d` keeps the client on its window.
    func requestJoinPane(paneID: TmuxPaneID, besidePaneID: TmuxPaneID) {
        let command = "join-pane -d -s %\(paneID.rawValue) -t %\(besidePaneID.rawValue)"
        queue.async { [self] in
            enqueueOnWriter(command: command, request: .joinPane)
        }
    }

    /// Moves `windowID` to window number `index` in this session. `-d` keeps the client on its window.
    func requestMoveWindow(windowID: TmuxWindowID, toIndex index: Int) {
        let command = "move-window -d -s @\(windowID.rawValue) -t :\(index)"
        queue.async { [self] in
            enqueueOnWriter(command: command, request: .moveWindow)
        }
    }

    /// Swaps two windows' places. tmux's client stays on a window number, not a window: without `-d` it keeps its
    /// number, which then holds the other window when the shown window is one of the two, and with `-d` it takes the
    /// source's new number. So the swap goes without `-d`, which leaves a background swap off the screen, and when
    /// the shown window is in it, `select-window` puts the client back on that window.
    func requestSwapWindows(windowID: TmuxWindowID, with other: TmuxWindowID) {
        let swap = "swap-window -s @\(windowID.rawValue) -t @\(other.rawValue)"
        queue.async { [self] in
            guard let shown = topology?.activeWindowID, shown == windowID || shown == other else {
                enqueueOnWriter(command: swap, request: .swapWindow)
                return
            }
            submitCommandGroupOnWriter(
                commands: [swap, "select-window -t @\(shown.rawValue)"],
                request: .swapWindow,
                drainOutbound: true
            )
        }
    }

    func requestSelectLayout(windowID: TmuxWindowID, layout: LayoutPreset) {
        let command = "select-layout -t @\(windowID.rawValue) \(layout.rawValue)"
        queue.async { [self] in
            enqueueOnWriter(command: command, request: .selectLayout)
        }
    }

    /// Titles `paneID`. False, with nothing sent, for a name that can't be one tmux word on one line.
    @discardableResult
    func requestRenamePane(paneID: TmuxPaneID, name: String) -> Bool {
        guard Self.isValidWindowName(name) else {
            VoiceMuxLog.info(.tmux, "renamePane.refused")
            return false
        }
        let command = "select-pane -t %\(paneID.rawValue) -T \(Self.literalName(name))"
        queue.async { [self] in
            enqueueOnWriter(command: command, request: .renamePane)
        }
        return true
    }

    /// `name` as one single-quoted tmux word that names exactly `name`: tmux expands formats in a
    /// window name, so each `#` is doubled, which also keeps a `#()` job from running.
    static func literalName(_ name: String) -> String {
        let escaped = name
            .replacingOccurrences(of: "#", with: "##")
            .replacingOccurrences(of: "'", with: #"'\''"#)
        return "'" + escaped + "'"
    }

    /// A split of a zoomed window keeps it zoomed, on the new pane; with the
    /// multi-pane zoom default on, a split of a window's only pane zooms the
    /// new pane. tmux 3.1 has no `split-window -Z`, so the zoom follows the
    /// split in the same command line.
    func requestSplit(paneID: TmuxPaneID, direction: SplitDirection) {
        let flags = switch direction {
        case .left: "-h -b"
        case .right: "-h"
        case .up: "-v -b"
        case .down: "-v"
        }
        queue.async { [self] in
            _ = admitActiveViewportClaimIfNeeded()
            let split = "split-window \(flags) -t %\(paneID.rawValue)"
            guard let window = window(containing: paneID),
                  let form = splitZoomForm(splitting: paneID, of: window)
            else {
                enqueueOnWriter(command: split, request: .splitPane)
                return
            }
            if form == .creatingZoom {
                // The split applies the default to the window it makes multi-pane.
                zoomDefault?.recordWindowChoice(window.id)
            }
            // Only the split is the user's request; once it succeeds, what
            // follows it is VoiceMux's to finish.
            guard admitZoomGroup(
                zoomCommands.split(split, windowID: window.id, form: form),
                request: .splitPane,
                completion: { index in
                    index == 0 ? .action(.splitPane, topologyRevisionAtSubmission: topologyRevision) : nil
                }
            ) else { return }
            _ = drainOutbound()
        }
    }

    private func splitZoomForm(
        splitting paneID: TmuxPaneID,
        of window: WindowInfo
    ) -> TmuxZoomCommands.SplitForm? {
        if zoomAfterSentLines(of: window) { return .keepingZoom }
        let splitsOnlyPane = topology?.panes.contains {
            $0.windowID == window.id && $0.id != paneID
        } == false
        return splitsOnlyPane && zoomDefault?.isEnabled == true ? .creatingZoom : nil
    }

    func requestClosePane(paneID: TmuxPaneID) {
        queue.async { [self] in enqueuePaneClosure(paneID) }
    }

    func requestCloseWindow(windowID: TmuxWindowID) {
        queue.async { [self] in enqueueWindowClosure(windowID) }
    }

    func requestSelectWindow(
        windowID: TmuxWindowID,
        preferredPaneID: TmuxPaneID? = nil
    ) {
        queue.async { [self] in
            submitNavigation(
                .window(windowID, preferredPaneID: preferredPaneID)
            )
        }
    }

    /// Sets `paneID`'s width or height to `cells`; tmux moves the border and reports the new layout.
    func requestResizePane(paneID: TmuxPaneID, axis: GhosttyPaneResizeAxis, cells: UInt32) {
        let flag = axis == .width ? "-x" : "-y"
        let command = "resize-pane -t %\(paneID.rawValue) \(flag) \(cells)"
        queue.async { [self] in
            enqueueOnWriter(command: command, request: .resizePane)
        }
    }

    func requestSelectPane(paneID: TmuxPaneID) {
        queue.async { [self] in
            submitNavigation(.pane(paneID))
        }
    }

    /// The user's own zoom choice; the multi-pane zoom default then leaves the
    /// pane's window alone.
    func requestSetPaneZoomed(paneID: TmuxPaneID, zoomed: Bool) {
        queue.async { [self] in
            if let window = window(containing: paneID) {
                zoomDefault?.recordWindowChoice(window.id)
            }
            submitNavigation(.zoom(paneID, desired: zoomed, byUser: false))
        }
    }

    /// Expects `paneID` to be the window's active pane: tmux zooms it in.
    ///
    /// A pinch: like `requestSetPaneZoomed`, but a zoom in is the user's own,
    /// unclaimed, so no release or reconnect undoes it. A zoom out unzooms
    /// whoever zoomed the window and drops this owner's mark.
    func requestUserZoom(paneID: TmuxPaneID, zoomed: Bool) {
        queue.async { [self] in
            if let window = window(containing: paneID) {
                zoomDefault?.recordWindowChoice(window.id)
            }
            submitNavigation(.zoom(paneID, desired: zoomed, byUser: true))
        }
    }

    /// Whether each multi-pane window is zoomed (or, off, unzoomed) by
    /// default, once per window, as topologies arrive. The client applies no
    /// default until this is first called.
    func setZoomMultipaneWindowsByDefault(_ enabled: Bool) {
        queue.async { [self] in
            if zoomDefault == nil {
                zoomDefault = TmuxMultipaneZoomDefaultPolicy(isEnabled: enabled)
                applyZoomDefault(afterSettingChange: false)
            } else if zoomDefault?.setEnabled(enabled) == true {
                applyZoomDefault(afterSettingChange: true)
            }
            _ = drainOutbound()
        }
    }

    /// The session is ending: ends the multi-pane zoom default, so no later
    /// topology zooms a window, and unzooms each window whose zoom is VoiceMux's
    /// or may become so by a command line tmux runs ahead of this release.
    func requestReleaseZoom() {
        queue.async { [self] in
            zoomDefault = nil
            let claimingWindowIDs = zoomsInFlight.filter { windowID, zoom in
                zoom.mayClaim && topology?.windows.contains(where: { $0.id == windowID }) == true
            }.keys
            for windowID in ownedZoomWindowIDs.union(claimingWindowIDs).sorted(by: { $0.rawValue < $1.rawValue }) {
                _ = admitZoomGroup(
                    zoomCommands.ensureUnzoomed(windowID: windowID),
                    request: .zoomPane,
                    completion: { _ in .unsettledAction(.zoomPane) }
                )
            }
            _ = drainOutbound()
        }
    }

    func requestCopyMode(paneID: TmuxPaneID) {
        queue.async { [self] in
            _ = admitActiveViewportClaimIfNeeded()
            enqueueOnWriter(
                command: "copy-mode -t %\(paneID.rawValue)",
                request: .copyMode
            )
        }
    }

    func claimActiveViewportIfNeeded() {
        queue.async { [self] in
            guard admitActiveViewportClaimIfNeeded() else { return }
            _ = drainOutbound()
        }
    }

    /// Reads `paneID`'s screen from tmux again, for a change tmux made to it that no `%output` carries: the "Pane is
    /// dead" line `remain-on-exit` draws, or the reset screen of `respawn-pane`.
    func requestRefreshPane(_ paneID: TmuxPaneID) {
        queue.async { [self] in
            preconditionOnWriterQueue()
            guard let client, outboundSink != nil, !shuttingDown else { return }
            let result = ghostty_tmux_client_refresh_pane(client, paneID.rawValue)
            guard result == GHOSTTY_TMUX_RESULT_OK else {
                VoiceMuxLog.info(.tmux, "pane.refreshRefused", ["pane": paneID.rawValue, "result": result.rawValue])
                if result == GHOSTTY_TMUX_RESULT_CLIENT_FAILED || result == GHOSTTY_TMUX_RESULT_CLOSED {
                    handleClientFailure(result)
                }
                return
            }
            _ = drainOutbound()
        }
    }

    func requestRefreshWindowPaneMetadata(windowID: TmuxWindowID) {
        queue.async { [self] in
            preconditionOnWriterQueue()
            guard let client, outboundSink != nil, !shuttingDown else { return }
            guard topology?.windows.contains(where: { $0.id == windowID }) == true else {
                return
            }
            let result = ghostty_tmux_client_refresh_window_pane_metadata(
                client,
                windowID.rawValue
            )
            guard result == GHOSTTY_TMUX_RESULT_OK else {
                if result == GHOSTTY_TMUX_RESULT_CLIENT_FAILED
                    || result == GHOSTTY_TMUX_RESULT_CLOSED {
                    handleClientFailure(result)
                }
                return
            }
            _ = drainOutbound()
        }
    }

    func reclaimActiveViewport() {
        queue.async { [self] in
            guard admitActiveViewportClaim(force: true) else { return }
            _ = drainOutbound()
        }
    }
}
