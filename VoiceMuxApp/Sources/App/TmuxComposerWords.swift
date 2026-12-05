import Foundation

/// The words each server's tmux config gives the composers' spell checker: `@voicemux-words`, the words file
/// `@voicemux-words-file` names, and the names of its aliases and collections, which a user types or says. A
/// server's words go when its config does, and the checker unlearns the ones no other server supplies.
@MainActor final class TmuxComposerWords: ComposerWordListProvider {
    private struct ServerWords {
        var config: [String] = []
        var file: [String] = []
    }

    private let vocabulary: ComposerVocabulary
    private var servers: [UUID: ServerWords] = [:]

    init(vocabulary: ComposerVocabulary = .shared) {
        self.vocabulary = vocabulary
        vocabulary.register(self)
    }

    var composerWords: [String] {
        servers.values.flatMap { $0.config + $0.file }
    }

    /// A server's config was read: its words replace the ones it had. Nil when it has none, or opted out.
    func setConfig(_ config: TmuxVoiceMuxConfig?, serverID: UUID) {
        guard let config else {
            forget(serverID: serverID)
            return
        }
        servers[serverID, default: ServerWords()].config = Self.words(in: config)
        vocabulary.refresh()
    }

    /// The words read from the server's words file; empty when it has none or it can't be read.
    func setFileWords(_ words: [String], serverID: UUID) {
        guard servers[serverID] != nil || !words.isEmpty else { return }
        servers[serverID, default: ServerWords()].file = words
        vocabulary.refresh()
    }

    func forget(serverID: UUID) {
        guard servers.removeValue(forKey: serverID) != nil else { return }
        vocabulary.refresh()
    }

    /// The option's words, and each alias's and collection's name and label, word by word. A name such as
    /// `deploy-prod` is taught whole and in its parts.
    static func words(in config: TmuxVoiceMuxConfig) -> [String] {
        var names: [String] = []
        for alias in config.aliases.values {
            names += [alias.name, alias.label]
        }
        for collection in config.collections {
            names += [collection.id, collection.title] + (collection.label.map { [$0] } ?? [])
        }
        var words = config.words
        for name in names {
            for word in name.split(whereSeparator: \.isWhitespace) {
                let trimmed = word.trimmingCharacters(in: .punctuationCharacters.union(.symbols))
                guard !trimmed.isEmpty else { continue }
                words.append(trimmed)
                let parts = trimmed.split { $0 == "-" || $0 == "_" }
                if parts.count > 1 { words += parts.map(String.init) }
            }
        }
        return words
    }
}
