import Combine
import Foundation
import SwiftUI

// The VoiceMux config each server's tmux holds: its cache, its words file and its switches.
extension VoiceMuxRootModel {
    /// Turns a saved server's tmux config on or off, as Edit Server's switch does, without its other fields.
    func setUsesTmuxConfig(_ isOn: Bool, forServer id: SavedServer.ID) async throws {
        guard var server = library.server(id: id) else { throw SavedServerLookupError.notFound }
        guard server.usesTmuxConfig != isOn else { return }
        server.usesTmuxConfig = isOn
        try await dependencies.profileRepository.saveServer(server)
        VoiceMuxLog.info(.settings, "server.usesTmuxConfig", ["on": isOn])
        updateLibrary(try await dependencies.profileRepository.loadSnapshot())
    }

    /// A session's monitor read its server's `@voicemux-*` options: they are cached and applied to that server's
    /// sessions. A server that opts out drops them and its cache.
    func receiveTmuxOptions(_ options: [String: String], serverID: SavedServer.ID) {
        // A server deleted while its session read is gone; caching its options would bring its file back.
        guard let server = library.server(id: serverID) else { return }
        guard server.usesTmuxConfig else {
            forgetTmuxConfig(serverID: serverID, reason: .optedOut)
            return
        }
        let entry = TmuxConfigCacheEntry(options: options, readAt: Date())
        writeTmuxConfigCache { await $0.save(entry, serverID: serverID) }
        tmuxConfigReads.noteCopy(readAt: entry.readAt, serverID: serverID)
        let config = TmuxVoiceMuxConfig.parse(options)
        logTmuxConfigApplied(config, optionCount: options.count, server: server, source: "live")
        setTmuxConfig(config, serverID: serverID)
        // Every live read reads the file again, so an edit to it is picked up when the options are.
        loadWordsFile(config.wordsFile, server: server, again: true)
    }

    /// Applies the server's cached options, so a session opens with them before its first read. A live read, or
    /// the server opting out, while the cache is read wins.
    func loadCachedTmuxConfig(for server: SavedServer) async {
        guard server.usesTmuxConfig else {
            writeTmuxConfigCache { await $0.delete(serverID: server.id) }
            return
        }
        guard tmuxConfigs[server.id] == nil,
              let entry = await dependencies.tmuxConfigCache.load(serverID: server.id),
              tmuxConfigs[server.id] == nil,
              (library.server(id: server.id) ?? server).usesTmuxConfig
        else { return }
        let config = TmuxVoiceMuxConfig.parse(entry.options)
        tmuxConfigReads.noteCopy(readAt: entry.readAt, serverID: server.id)
        logTmuxConfigApplied(config, optionCount: entry.options.count, server: server, source: "cache")
        setTmuxConfig(config, serverID: server.id)
        loadWordsFile(config.wordsFile, server: server, again: false)
    }

    /// Reads the server's words file over SFTP and gives its words to the composers. A file that is missing, too
    /// large or can't be read leaves its words out, and is logged. `again` reads a path already read.
    private func loadWordsFile(_ path: String?, server: SavedServer, again: Bool) {
        let serverID = server.id
        guard let path else {
            wordsFileLoads.removeValue(forKey: serverID)?.task.cancel()
            composerWords.setFileWords([], serverID: serverID)
            return
        }
        if !again, wordsFileLoads[serverID]?.path == path { return }
        wordsFileLoads[serverID]?.task.cancel()
        let task = Task { [weak self] in
            guard let words = await self?.readWordsFile(path, server: server),
                  let self, !Task.isCancelled, self.tmuxConfigs[serverID]?.wordsFile == path
            else { return }
            self.composerWords.setFileWords(words, serverID: serverID)
        }
        wordsFileLoads[serverID] = (path, task)
    }

    /// The words in the file, or nil if it can't be read. Never logs the words, nor the path.
    private func readWordsFile(_ path: String, server: SavedServer) async -> [String]? {
        do {
            let sshAuth = try await resolveSSHAuth(for: server)
            let fileTarget = target(
                server: server,
                workspace: SavedWorkspace(serverID: server.id, sessionName: ""),
                sshAuth: sshAuth
            )
            let data = try await dependencies.readServerFile(
                for: fileTarget,
                path: TmuxWordList.sftpPath(path),
                maximumByteCount: TmuxWordList.maxFileBytes
            )
            // A file saved with Windows line endings reads as one with newlines.
            let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
            let reading = TmuxWordList.read(text)
            logger.log(.info, .settings, "tmuxConfig.wordsFileRead", [
                "server_id": server.id.uuidString,
                "bytes": data.count,
                "words": reading.words.count,
                "problems": reading.problems.count,
                "codes": Set(reading.problems.map(\.code.rawValue)).sorted().joined(separator: ","),
            ])
            return reading.words
        } catch is CancellationError {
            return nil
        } catch {
            // A read given up for a newer one isn't a failure.
            if Task.isCancelled { return nil }
            logger.log(.error, .settings, "tmuxConfig.wordsFileFailed", [
                "server_id": server.id.uuidString,
            ], error: error)
            return []
        }
    }

    /// Logs a read being applied: counts, and each problem's code and option name. Never the options' values,
    /// nor the problems' messages, which quote them.
    private func logTmuxConfigApplied(
        _ config: TmuxVoiceMuxConfig,
        optionCount: Int,
        server: SavedServer,
        source: StaticString
    ) {
        logger.log(.info, .settings, "tmuxConfig.reloadApplied", [
            "server_id": server.id.uuidString,
            "options": optionCount,
            "problems": config.problems.count,
            "source": source,
        ])
        guard !config.problems.isEmpty else { return }
        logger.log(.info, .settings, "tmuxConfig.problems", [
            "server_id": server.id.uuidString,
            "count": config.problems.count,
            "codes": Set(config.problems.map(\.code.rawValue)).sorted().joined(separator: ","),
            "options": Set(config.problems.map(\.option)).sorted().joined(separator: ","),
            "source": source,
        ])
    }

    /// Drops the tmux config of each server that opted out or is gone, so its sessions fall back to this
    /// device's settings and the built-in defaults.
    func forgetTmuxConfigsNoLongerUsed() {
        for serverID in Array(tmuxConfigs.keys) where library.server(id: serverID)?.usesTmuxConfig != true {
            forgetTmuxConfig(serverID: serverID, reason: library.server(id: serverID) == nil ? .deleted : .optedOut)
        }
    }

    /// Whether a session on the server is open to read its tmux config with.
    func canReadTmuxConfigAgain(serverID: SavedServer.ID) -> Bool {
        activeSessions.contains { $0.target.server.id == serverID }
    }

    /// Settings' Try Again: the server's open sessions read its tmux config at once.
    func readTmuxConfigAgain(serverID: SavedServer.ID) {
        VoiceMuxLog.info(.settings, "tmuxConfig.readAgain")
        for session in activeSessions where session.target.server.id == serverID {
            terminalRuntimes[TerminalRuntimeAttemptKey(session: session)]?.readTmuxConfigAgain()
        }
    }

    /// A server whose tmux config is switched off stops reading and watching it in its open sessions; one
    /// switched back on reads it at once.
    func applyTmuxConfigSwitches(since previous: ConnectionLibrarySnapshot) {
        for server in library.servers {
            guard let before = previous.server(id: server.id), before.usesTmuxConfig != server.usesTmuxConfig
            else { continue }
            for session in activeSessions where session.target.server.id == server.id {
                terminalRuntimes[TerminalRuntimeAttemptKey(session: session)]?.setUsesTmuxConfig(server.usesTmuxConfig)
            }
        }
    }

    private enum TmuxConfigForgetReason: String {
        case optedOut, deleted
    }

    private func forgetTmuxConfig(serverID: SavedServer.ID, reason: TmuxConfigForgetReason) {
        writeTmuxConfigCache { await $0.delete(serverID: serverID) }
        tmuxConfigReads.forget(serverID: serverID)
        guard tmuxConfigs[serverID] != nil else { return }
        logger.log(.info, .settings, "tmuxConfig.forgotten", [
            "server_id": serverID.uuidString,
            "reason": reason.rawValue,
        ])
        setTmuxConfig(nil, serverID: serverID)
    }

    private func setTmuxConfig(_ config: TmuxVoiceMuxConfig?, serverID: SavedServer.ID) {
        guard tmuxConfigs[serverID] != config else { return }
        storeTmuxConfig(config, serverID: serverID)
        composerWords.setConfig(config, serverID: serverID)
        if config?.wordsFile == nil {
            wordsFileLoads.removeValue(forKey: serverID)?.task.cancel()
        }
        applyTerminalSettingsToActiveSessions(onServer: serverID)
        for session in activeSessions where session.target.server.id == serverID {
            terminalRuntimes[TerminalRuntimeAttemptKey(session: session)]?.applyPaneAppConfig(config)
        }
    }

    @discardableResult
    func writeTmuxConfigCache(
        _ write: @escaping @Sendable (any TmuxConfigCacheStore) async -> Void
    ) -> Task<Void, Never> {
        let previous = tmuxConfigCacheWrites
        let cache = dependencies.tmuxConfigCache
        let task = Task {
            await previous?.value
            await write(cache)
        }
        tmuxConfigCacheWrites = task
        return task
    }
}
