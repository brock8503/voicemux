import Foundation

/// Reads the server's prefix keys and prefix table over the control connection once the session is attached, so
/// the prefix and its bindings work as in a tmux client. tmux tells a control client nothing when a binding
/// changes, so the table is read again on each attach (a reconnect, or `start` again). Only counts are logged,
/// never a key or a command from the user's config. The screen model runs it only for a server whose tmux config the
/// user lets the app read.
@MainActor
final class TmuxKeyTableReader {
    var onTable: (@MainActor (TmuxPrefixKeyTable) -> Void)?

    private let run: @MainActor (String) async throws -> String
    private let logger: VoiceMuxLogger
    private var task: Task<Void, Never>?

    init(run: @escaping @MainActor (String) async throws -> String, logger: VoiceMuxLogger = .shared) {
        self.run = run
        self.logger = logger
    }

    deinit {
        task?.cancel()
    }

    func start() {
        task?.cancel()
        task = Task { [weak self] in await self?.read() }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    /// The read itself, for tests: the four commands in turn, then the table.
    func read() async {
        let table: TmuxPrefixKeyTable
        do {
            let prefix = try await run(TmuxPrefixKeyTable.prefixCommand)
            let prefix2 = try await run(TmuxPrefixKeyTable.prefix2Command)
            let repeatTime = try await run(TmuxPrefixKeyTable.repeatTimeCommand)
            let listKeys = try await run(TmuxPrefixKeyTable.listKeysCommand)
            table = TmuxPrefixKeyTable.parse(prefix: prefix, prefix2: prefix2, repeatTime: repeatTime, listKeys: listKeys)
        } catch {
            guard !(error is CancellationError), !Task.isCancelled else { return }
            logger.log(.error, .tmux, "tmuxKeys.readFailed", ["table": "prefix"], error: error)
            return
        }
        guard !Task.isCancelled else { return }
        logger.log(.info, .tmux, "tmuxKeys.read", [
            "table": "prefix",
            "bindings": table.bindings.count,
            "skipped": table.skippedCount,
            "prefixes": table.prefixes.count,
        ])
        onTable?(table)
    }
}
