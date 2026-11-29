import Foundation

enum JSONFileStoreError: LocalizedError, Sendable {
    case invalidDirectory(URL)
    case readFailed(URL, String)
    case decodeFailed(URL, String)
    case encodeFailed(URL, String)
    case writeFailed(URL, String)

    var errorDescription: String? {
        switch self {
        case .invalidDirectory(let url):
            return "VoiceMux could not create \(url.path)."
        case .readFailed(let url, let message):
            return "VoiceMux could not read \(url.lastPathComponent): \(message)"
        case .decodeFailed(let url, let message):
            return "VoiceMux could not decode \(url.lastPathComponent): \(message)"
        case .encodeFailed(let url, let message):
            return "VoiceMux could not encode \(url.lastPathComponent): \(message)"
        case .writeFailed(let url, let message):
            return "VoiceMux could not write \(url.lastPathComponent): \(message)"
        }
    }
}

actor JSONFileStore<Record: Codable & Sendable> {
    private let fileURL: URL
    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    /// Whether a record that fails to decode with this error is one VoiceMux no longer keeps, so a load drops it
    /// instead of failing: a session saved on a backend VoiceMux has since removed.
    private let isRetiredRecord: @Sendable (Error) -> Bool

    init(
        fileURL: URL,
        fileManager: FileManager = .default,
        encoder: JSONEncoder = JSONEncoder(),
        decoder: JSONDecoder = JSONDecoder(),
        isRetiredRecord: @escaping @Sendable (Error) -> Bool = { _ in false }
    ) {
        self.isRetiredRecord = isRetiredRecord
        self.fileURL = fileURL
        self.fileManager = fileManager
        self.encoder = encoder
        self.decoder = decoder
        self.encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    }

    func load(defaultValue: [Record] = []) throws -> [Record] {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return defaultValue
        }

        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw JSONFileStoreError.readFailed(fileURL, error.localizedDescription)
        }

        do {
            decoder.userInfo[RetirableRecord<Record>.isRetiredKey] = isRetiredRecord
            return try decoder.decode([RetirableRecord<Record>].self, from: data).compactMap(\.record)
        } catch {
            throw JSONFileStoreError.decodeFailed(fileURL, error.localizedDescription)
        }
    }

    func save(_ records: [Record]) throws {
        let directory = fileURL.deletingLastPathComponent()
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw JSONFileStoreError.invalidDirectory(directory)
        }

        let data: Data
        do {
            data = try encoder.encode(records)
        } catch {
            throw JSONFileStoreError.encodeFailed(fileURL, error.localizedDescription)
        }

        do {
            try data.write(to: fileURL, options: .atomic)
        } catch {
            throw JSONFileStoreError.writeFailed(fileURL, error.localizedDescription)
        }
    }
}

/// A record as a load reads it: nil when it's one the store no longer keeps.
private struct RetirableRecord<Record: Decodable>: Decodable {
    static var isRetiredKey: CodingUserInfoKey { CodingUserInfoKey(rawValue: "voicemux.isRetiredRecord")! }

    let record: Record?

    init(from decoder: Decoder) throws {
        do {
            record = try Record(from: decoder)
        } catch {
            guard let isRetired = decoder.userInfo[Self.isRetiredKey] as? @Sendable (Error) -> Bool,
                  isRetired(error)
            else { throw error }
            record = nil
        }
    }
}
