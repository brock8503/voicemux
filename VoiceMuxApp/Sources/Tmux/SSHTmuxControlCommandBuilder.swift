/// The commands that run tmux on a server, through `RemoteProgramCommand`: the SSH login shell only parses
/// the wrapper, so fish and csh need not understand POSIX syntax.
enum SSHTmuxControlCommandBuilder {
    /// `=` makes tmux match the name exactly; without it, tmux takes a session whose name starts with it. Before
    /// attaching, the script prints the server's identity (`TmuxServerIdentity.format`), which the channel's router
    /// reads from the output before tmux's protocol.
    ///
    /// `renamedFrom`, for a reattach, is the server and session the last client attached to. When no session has the
    /// name any more and that server still has that session (its id, the server's pid and the session's creation
    /// time all as they were), the attach goes to it by its id: it was renamed while the link was down, so the app
    /// never heard. A restarted server numbers its sessions from the start again, which the pid tells apart.
    static func controlSessionCommand(
        tmuxExecutable: String,
        sessionName: String,
        opening: SessionOpening,
        initialViewport: TmuxControlViewport,
        renamedFrom server: TmuxServerIdentity? = nil
    ) -> String {
        let fallback = opening == .attach ? server : nil
        let target = fallback == nil ? "=$session" : "$target"
        let open = switch opening {
        case .attach:
            #"exec "$resolved" -u -C attach-session -t "\#(target)""#
        case .create:
            #"exec "$resolved" -u -C new-session -A -s "$session" -x \#(initialViewport.columns) -y \#(initialViewport.rows)"#
        }
        var arguments = [sessionName]
        var findsRenamed: [String] = []
        if let fallback {
            arguments += ["$\(fallback.sessionID)", "\(fallback.serverPID) \(fallback.sessionCreated)"]
            // `$3` is the session's id and `$4` the server's pid and the session's creation time, as they were.
            let found = ##""$("$resolved" display-message -p -t "$(printf %b "$3"):" "#{pid} #{session_created}""##
                + #" 2> /dev/null)""#
            findsRenamed = [
                #"target="=$session""#,
                #"if ! "$resolved" has-session -t "$target" 2> /dev/null && [ \#(found) = "$(printf %b "$4")" ]; "#
                    + #"then target=$(printf %b "$3"); fi"#
            ]
        }
        return RemoteProgramCommand.command(
            program: tmuxExecutable,
            arguments: arguments,
            body: [
                "TERM=xterm-256color",
                "export TERM",
                #"session=$(printf %b "$2")"#
            ] + findsRenamed + [
                // Which server and session this is, for a reconnect's kitty carry (`TmuxServerIdentity`): `=name:`
                // names the session exactly; an absent one prints empty fields, which don't parse.
                #""$resolved" display-message -p -t "\#(target):" "\#(TmuxServerIdentity.format)" 2> /dev/null"#,
                open,
            ]
        )
    }

    /// Discovery runs on an ordinary SSH exec channel, never the control-mode channel. After the ready marker
    /// it prints where it found tmux, then one line per session: its window count, a space, and its name.
    static func listSessionsCommand(tmuxExecutable: String) -> String {
        RemoteProgramCommand.command(program: tmuxExecutable, body: [
            "LC_ALL=C",
            "export LC_ALL",
            #"printf "%s\n" "$resolved""#,
            "exec \"$resolved\" list-sessions -F \"#{session_windows} #{session_name}\"",
        ])
    }
}
