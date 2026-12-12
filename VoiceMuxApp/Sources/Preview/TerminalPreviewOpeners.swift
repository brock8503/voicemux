import Foundation

/// Each shown terminal's way to open its preview drawer, as a tap on a path or address opens it, kept by the
/// terminal's screen model, so the voice agent's `open_link` opens the same drawer. The model is held weakly.
@MainActor enum TerminalPreviewOpeners {
    /// Opens `candidate`, printed in the pane of the surface `UUID`; false when the terminal has no preview.
    typealias Opener = @MainActor (UUID, TerminalPreviewCandidate) -> Bool

    private struct Entry {
        weak var owner: AnyObject?
        let open: Opener
    }

    private static var entries: [ObjectIdentifier: Entry] = [:]

    static func register(_ open: @escaping Opener, for owner: AnyObject) {
        entries = entries.filter { $0.value.owner != nil }
        entries[ObjectIdentifier(owner)] = Entry(owner: owner, open: open)
    }

    static func opener(for owner: AnyObject) -> Opener? {
        guard let entry = entries[ObjectIdentifier(owner)], entry.owner === owner else { return nil }
        return entry.open
    }
}
