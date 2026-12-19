import Foundation

// The client debug stream: each tmux session sends its log, and a screenshot when asked, to a server whose "Share
// debug info" switch is on, in test builds only.
extension VoiceMuxRootModel {
    /// Whether sessions with `server` share: the build allows it and the server's switch (or a simulator build) says
    /// so. The UI tests' simulated tmux has no debug SFTP, so it never shares whatever this says.
    static func sharesDebugInfo(_ server: SavedServer) -> Bool {
        DebugShare.isAvailable() && DebugShare.defaultForNewSession(server: server, isSimulatedTransport: false)
    }

    func applyDebugShare(
        to screen: TmuxScreenModel,
        for session: ActiveTerminalSession,
        carrying inbox: TmuxDebugLineInbox? = nil
    ) {
        let server = library.server(id: session.target.server.id) ?? session.target.server
        screen.configureDebugStream(
            sftp: dependencies.makeDebugSFTP(for: session.target),
            isOn: Self.sharesDebugInfo(server),
            carrying: inbox
        )
    }

    /// A server whose switch changed starts or stops sharing in its open sessions at once.
    func applyDebugShareSwitches(since previous: ConnectionLibrarySnapshot) {
        for server in library.servers {
            guard let before = previous.server(id: server.id), before.sharesDebugInfo != server.sharesDebugInfo
            else { continue }
            for session in activeSessions where session.target.server.id == server.id {
                guard case .tmux(let screen)? = terminalRuntimes[TerminalRuntimeAttemptKey(session: session)]
                else { continue }
                applyDebugShare(to: screen, for: session)
            }
        }
    }
}
