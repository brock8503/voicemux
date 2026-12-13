import Foundation

/// The location bar through a reconnect. The new terminal starts knowing no window and no pane names, so its
/// own title would come in by parts; the last location the session knew shows instead until the new one is known,
/// then the bar follows the terminal's own, switching once.
///
/// The names come with the reconnect's hydration, after the history: over a slow link that is many seconds after
/// the new screen is up, so the carried location stays for as long as that takes. A first titles read that fails
/// ends the wait then (`paneNamesReadFailed`), and `waitSeconds` is only a safety cap for names that never come
/// any other way; after either the bar shows what it knows.
enum GhosttyCarriedLocation {
    /// The most a reconnected terminal shows the carried location while its own isn't known: far longer than a
    /// slow link's hydration, which took 14 s at 16 KB/s with 1500 rows of history.
    static let waitSeconds = 45.0

    /// The title the bar shows: `carried` until `live` is known or the wait ended, then `live`. A window `live`
    /// knows that isn't the carried one (switched to while the names are still coming) shows at once.
    static func shown(
        live: TerminalLocationTitle, liveKnown: Bool, waitEnded: Bool, carried: TerminalLocationTitle?
    ) -> TerminalLocationTitle {
        guard let carried, !liveKnown, !waitEnded else { return live }
        if let window = live.window, window != carried.window { return live }
        return carried
    }

    /// Whether the wait for the terminal's own location is over: it timed out or its pane names can't be read, unless
    /// the last screen shows behind a failure's card, whose location stays with it.
    static func isWaitOver(timedOut: Bool, namesUnreadable: Bool, lastScreenBehindCard: Bool) -> Bool {
        (timedOut || namesUnreadable) && !lastScreenBehindCard
    }

    /// Whether `title` is the terminal's whole location: its window is in and the panes' names have been read.
    static func isKnown(_ title: TerminalLocationTitle, hasPaneNames: Bool) -> Bool {
        title.window != nil && hasPaneNames
    }
}
