import Foundation

extension TmuxDebugChannel {
    /// How many answered request ids are kept, so tmux reporting one again (as it does after a reconnect) is
    /// answered once.
    static let answeredRequestLimit = 32

    /// tmux reports the client's `@voicemux-shot-<client>` option: a new request id gets the window, or the reason
    /// there is none. An id already answered, an empty value or one `voicemux-shot` didn't make is ignored.
    func subscriptionChanged(name: String, value: String) {
        guard name == TmuxDebugPaths.subscriptionName,
              isAttached,
              let key = clientKey,
              let id = TmuxDebugPaths.requestID(fromValue: value),
              !answeredRequests.contains(id)
        else { return }
        answeredRequests.append(id)
        if answeredRequests.count > Self.answeredRequestLimit { answeredRequests.removeFirst() }
        let shot = isEnabled ? snapshot() : .failed(TmuxDebugShot.sharingOffReason)
        let generation = generation
        Task { [weak self] in await self?.upload(shot, id: id, key: key, generation: generation) }
    }

    private func upload(_ shot: TmuxDebugShot, id: String, key: String, generation: Int) async {
        let finalPath: String
        let data: Data
        switch shot {
        case .png(let png):
            finalPath = "\(TmuxDebugPaths.shots(key: key))/\(id).png"
            data = png
        case .failed(let reason):
            finalPath = "\(TmuxDebugPaths.shots(key: key))/\(id).error"
            data = Data((reason + "\n").utf8)
        }
        let localURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicemux-shot-\(id)-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: localURL) }
        do {
            guard generation == self.generation else { return }
            try data.write(to: localURL)
            try await prepareDirectories(key: key)
            // Written under a temporary name and renamed into place, so `voicemux-shot` never reads half a file.
            let partPath = finalPath + ".part"
            try await sftp { client in
                try await client.uploadFile(from: localURL, to: partPath, progress: { _ in })
                try await client.renameFile(from: partPath, to: finalPath)
            }
            switch shot {
            case .png: VoiceMuxLog.info(.tmux, "debugStream.shot", ["id": id, "bytes": data.count])
            case .failed(let reason): VoiceMuxLog.info(.tmux, "debugStream.shot", ["id": id, "reason": reason])
            }
        } catch {
            if generation == self.generation { directoriesReady = false }
            VoiceMuxLog.warning(.tmux, "debugStream.shotFailed", ["id": id], error: error)
        }
    }
}
