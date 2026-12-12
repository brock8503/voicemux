import Darwin
import Foundation

/// The live SSH cleanup harness's side of the protocol (`scripts/voicemux_live_ui_test_with_cleanup.sh`), shared by
/// the live UI tests. The harness gives each run a directory, handed to the test runner as
/// `TEST_RUNNER_VOICEMUX_LIVE_RUN_DIR`, holding a marker (`harness.txt`) and each test's records
/// (`tests/<method>.sessions`, `.expectations`, `.awaiting-cleanup`).
struct LiveSSHHarness {
    struct Error: Swift.Error, CustomStringConvertible {
        let description: String
    }

    /// The test's XCTest name, "-[VoiceMuxUITests.SomeTests testLiveExample]".
    let testName: String

    init(testName: String) {
        self.testName = testName
    }

    var runDirectory: URL? {
        guard let path = ProcessInfo.processInfo.environment["VOICEMUX_LIVE_RUN_DIR"], !path.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// The letter that, after the toolbar's Ctrl, types the live server's tmux prefix: the marker's `tmuxPrefix`
    /// ("C-z" gives "z"), or tmux's own "b" when the harness didn't say or the prefix isn't Ctrl and a letter.
    func tmuxPrefixLetter() -> String {
        guard let prefix = fieldsIfEnabled()?["tmuxPrefix"], prefix.count == 3, prefix.hasPrefix("C-"),
              let letter = prefix.last, letter.isLetter else { return "b" }
        return String(letter).lowercased()
    }

    /// The marker's fields, or nil when it is missing, stale (30 minutes) or its process is gone.
    func fieldsIfEnabled() -> [String: String]? {
        guard
            let url = runDirectory?.appendingPathComponent("harness.txt"),
            let data = try? Data(contentsOf: url),
            let value = String(data: data, encoding: .utf8)
        else {
            return nil
        }

        let fields = value
            .split(whereSeparator: \.isNewline)
            .reduce(into: [String: String]()) { result, line in
                let parts = line.split(separator: "=", maxSplits: 1)
                guard parts.count == 2 else { return }
                result[String(parts[0])] = String(parts[1])
            }

        guard
            let pidString = fields["pid"],
            let pid = Int32(pidString),
            let startedAtString = fields["startedAt"],
            let startedAt = TimeInterval(startedAtString)
        else {
            return nil
        }

        let markerAge = Date().timeIntervalSince1970 - startedAt
        guard markerAge >= 0, markerAge <= 30 * 60 else { return nil }

        return processExists(pid) ? fields : nil
    }

    private func processExists(_ pid: Int32) -> Bool {
        guard pid > 1 else { return false }

        let result = Darwin.kill(pid_t(pid), 0)
        if result == 0 {
            return true
        }

        return errno == EPERM
    }

    /// XCTest names a test "-[VoiceMuxUITests.VoiceMuxAppUITests testLiveExample]".
    var testMethod: String {
        String(testName.split(separator: " ").last?.dropLast() ?? "")
    }

    /// Each test records its generated tmux sessions and tmux expectations in its own files, which the harness
    /// checks and cleans up as soon as the test ends.
    func recordPath(_ kind: String) -> String? {
        runDirectory?
            .appendingPathComponent("tests/\(testMethod).\(kind)")
            .path
    }

    /// Appends `line` to the file at `path`, creating it.
    func append(_ line: String, to path: String) throws {
        let url = URL(fileURLWithPath: path)
        let data = Data(line.utf8)
        if FileManager.default.fileExists(atPath: path) {
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
            try handle.close()
        } else {
            try data.write(to: url, options: .atomic)
        }
    }

    /// The harness checks and cleans up after a live test once XCTest reports its result, by which time the next
    /// test may have started. So each test creates `<test>.awaiting-cleanup` in setUp, before its body runs; the
    /// harness removes it when it is done with the test, and the next test waits for that in setUp. If the harness
    /// could not remove the test's sessions, it keeps the marker and writes "cleanup failed" in it.
    func waitForEarlierCleanupThenMarkThisTest() throws {
        guard let records = runDirectory?.appendingPathComponent("tests", isDirectory: true) else {
            return
        }
        let suffix = ".awaiting-cleanup"
        let timeout: TimeInterval = 120
        let started = Date()
        while true {
            let awaiting = try FileManager.default.contentsOfDirectory(atPath: records.path)
                .filter { $0.hasSuffix(suffix) }
            if awaiting.isEmpty {
                break
            }
            for marker in awaiting {
                if let contents = FileManager.default.contents(atPath: records.appendingPathComponent(marker).path),
                   !contents.isEmpty {
                    throw Error(
                        description: "The cleanup harness could not remove the tmux sessions of \(marker.dropLast(suffix.count)); refusing to start a test that could see them."
                    )
                }
            }
            guard Date().timeIntervalSince(started) < timeout else {
                throw Error(
                    description: "The cleanup harness has not finished with \(awaiting.joined(separator: ", ")) after \(Int(timeout)) s; refusing to start a test that could see its tmux sessions."
                )
            }
            // Polls the harness's files, not the UI, so there is no element to wait on; spinning the
            // run loop keeps the test runner responsive meanwhile.
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        let waited = Date().timeIntervalSince(started)
        if waited >= 0.2 {
            print(String(format: "Waited %.1f s for the cleanup harness to finish the previous test.", waited))
        }
        try Data().write(to: records.appendingPathComponent(testMethod + suffix))
    }
}
