import Foundation
@testable import VoiceMux

/// A `VoiceMuxLogger` writing to its own temporary folder, so a test reads back exactly the lines the code it
/// handed the logger to wrote, as they would reach the log file.
final class TestLogSink: @unchecked Sendable {
    let logger: VoiceMuxLogger
    private let store: VoiceMuxLogStore
    private let directory: URL

    init() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("TestLogSink-\(UUID().uuidString)")
        store = VoiceMuxLogStore(directory: directory)
        let settings = VoiceMuxLogSettings(defaults: UserDefaults(suiteName: "TestLogSink-\(UUID().uuidString)")!)
        logger = VoiceMuxLogger(store: store, settings: settings, subsystem: "voicemux.tests")
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Every line written so far, oldest first.
    var lines: [String] {
        store.flush()
        return store.files()
            .map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }
            .joined()
            .split(separator: "\n")
            .map(String.init)
    }

    /// The lines for `event`, each `ISO8601ms level category event key=value...`.
    func lines(_ event: String) -> [String] {
        lines.filter { line in
            let parts = line.split(separator: " ", maxSplits: 4)
            return parts.count > 3 && parts[3] == event
        }
    }

    /// Whether `event` was written at `level` in `category`.
    func contains(_ level: String, _ category: String, _ event: String) -> Bool {
        lines(event).contains { line in
            let parts = line.split(separator: " ", maxSplits: 4)
            return parts[1] == level && parts[2] == category
        }
    }
}
