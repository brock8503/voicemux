import Foundation
import Observation

/// Which servers' tmux config couldn't be read on the last try, and when the copy in use was read, for the
/// warning line in Settings' tmux section. A failure clears on the next good read, with nothing shown.
@MainActor
@Observable
final class TmuxConfigReadState {
    private(set) var failedServers: Set<UUID> = []
    /// When each server's copy in use was read: by a live read, or as its cache says.
    private(set) var readAt: [UUID: Date] = [:]

    func noteRead(_ result: Result<Void, any Error>, serverID: UUID) {
        switch result {
        case .success: failedServers.remove(serverID)
        case .failure: failedServers.insert(serverID)
        }
    }

    func noteCopy(readAt date: Date, serverID: UUID) {
        readAt[serverID] = date
    }

    func forget(serverID: UUID) {
        failedServers.remove(serverID)
        readAt.removeValue(forKey: serverID)
    }

    /// What the tmux config row's count is of: the server's config, an earlier copy while a read fails, or
    /// nothing, when a read failed with no copy to fall back on.
    enum Copy: Equatable {
        case current, earlier, none
    }

    func copy(serverID: UUID) -> Copy {
        guard failedServers.contains(serverID) else { return .current }
        return readAt[serverID] == nil ? .none : .earlier
    }

    /// Settings' line: "Couldn't read the server's tmux config. Using the copy read 4m ago."
    func warning(serverID: UUID, now: Date = Date()) -> String? {
        guard failedServers.contains(serverID) else { return nil }
        let title = "Couldn’t read the server’s tmux config."
        guard let date = readAt[serverID] else { return title }
        return "\(title) Using the copy read \(SessionLastOpenedText.shortValue(for: date, relativeTo: now))."
    }
}
