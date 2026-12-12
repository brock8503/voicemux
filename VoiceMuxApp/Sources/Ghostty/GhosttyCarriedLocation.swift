import Foundation

/// The location bar through a reconnect. The new terminal starts knowing no window and no pane names, so its
/// own title would come in by parts; the last location the session knew shows instead until the new one is known,
/// or until the wait for it ends (`waitSeconds`), then the bar follows the terminal's own, switching once.
enum GhosttyCarriedLocation {
    /// How long a reconnected terminal shows the carried location while its own isn't known.
    static let waitSeconds = 3.0

    /// The title the bar shows: `carried` until `live` is known or the wait ended, then `live`.
    static func shown(
        live: TerminalLocationTitle, liveKnown: Bool, waitEnded: Bool, carried: TerminalLocationTitle?
    ) -> TerminalLocationTitle {
        guard let carried, !liveKnown, !waitEnded else { return live }
        return carried
    }

    /// Whether `title` is the terminal's whole location: its window is in and the panes' names have been read.
    static func isKnown(_ title: TerminalLocationTitle, hasPaneNames: Bool) -> Bool {
        title.window != nil && hasPaneNames
    }
}
