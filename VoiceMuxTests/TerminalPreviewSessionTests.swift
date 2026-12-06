import Foundation
import XCTest

@testable import VoiceMux

@MainActor
final class TerminalPreviewSessionTests: XCTestCase {
    func testReplacementIgnoresLateCompletionFromCancelledRequest() async throws {
        let tempRoot = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let client = filePreviewClient { path in
            if path.hasSuffix("first.txt") {
                try? await Task.sleep(for: .milliseconds(120))
            }
            return try Self.makeResource(path: path, in: tempRoot)
        }
        let session = TerminalPreviewSession(
            client: client,
            serverDisplayName: "Server",
            canPreview: { _ in true }
        )

        open(path: "/tmp/first.txt", in: session)
        try await Task.sleep(for: .milliseconds(10))
        open(path: "/tmp/second.txt", in: session)

        try await waitUntil("replacement did not become ready") {
            guard case .ready(let candidate, _) = session.state else { return false }
            return candidate.remotePath == "/tmp/second.txt"
        }
        try await Task.sleep(for: .milliseconds(150))
        guard case .ready(let finalCandidate, _) = session.state else {
            return XCTFail("expected ready replacement")
        }
        XCTAssertEqual(finalCandidate.remotePath, "/tmp/second.txt")
    }

    func testCloseCancelsPresentationAndLateCompletionCannotReopenIt() async throws {
        let tempRoot = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let client = filePreviewClient { path in
            try? await Task.sleep(for: .milliseconds(80))
            return try Self.makeResource(path: path, in: tempRoot)
        }
        let session = TerminalPreviewSession(
            client: client,
            serverDisplayName: "Server",
            canPreview: { _ in true }
        )

        open(path: "/tmp/slow.txt", in: session)
        session.close()
        try await Task.sleep(for: .milliseconds(120))

        if case .idle = session.state {
            XCTAssertFalse(session.isPresented)
        } else {
            XCTFail("a closed preview must remain idle")
        }
    }

    func testCloseWhileResolvingDoesNotStartFileLoad() async throws {
        let resolutions = PreviewAttemptCounter()
        let loads = PreviewAttemptCounter()
        let client = filePreviewClient { _ in
            _ = await loads.next()
            throw PreviewTestError.failed
        }
        let session = TerminalPreviewSession(
            client: client,
            serverDisplayName: "Server",
            canPreview: { _ in true }
        )

        session.open(
            request(path: "README.md"),
            resolvingPathWith: {
                _ = await resolutions.next()
                try? await Task.sleep(for: .seconds(1))
                return "/tmp/README.md"
            }
        )
        for _ in 0..<100 {
            if await resolutions.value() != 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let resolutionCount = await resolutions.value()
        XCTAssertEqual(resolutionCount, 1)

        session.close()
        try await Task.sleep(for: .milliseconds(50))

        let loadCount = await loads.value()
        XCTAssertEqual(loadCount, 0)
        if case .idle = session.state {
            XCTAssertFalse(session.isPresented)
        } else {
            XCTFail("a closed preview must remain idle")
        }
    }

    func testRetryReusesFailedRequest() async throws {
        let tempRoot = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let attempts = PreviewAttemptCounter()
        let client = filePreviewClient { path in
            if await attempts.next() == 1 {
                throw PreviewTestError.failed
            }
            return try Self.makeResource(path: path, in: tempRoot)
        }
        let session = TerminalPreviewSession(
            client: client,
            serverDisplayName: "Server",
            canPreview: { _ in true }
        )

        open(path: "/tmp/retry.txt", in: session)
        try await waitUntil("request did not fail") {
            if case .failed = session.state { return true }
            return false
        }
        session.restart()
        try await waitUntil("retry did not become ready") {
            if case .ready = session.state { return true }
            return false
        }

        guard case .ready(let candidate, _) = session.state else {
            return XCTFail("expected ready retry")
        }
        XCTAssertEqual(candidate.remotePath, "/tmp/retry.txt")
        let attemptCount = await attempts.value()
        XCTAssertEqual(attemptCount, 2)
    }

    func testRetryReusesResolvedPathWithoutResolvingAgain() async throws {
        let tempRoot = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let resolutions = PreviewAttemptCounter()
        let attempts = PreviewAttemptCounter()
        let client = filePreviewClient { path in
            if await attempts.next() == 1 {
                throw PreviewTestError.failed
            }
            return try Self.makeResource(path: path, in: tempRoot)
        }
        let session = TerminalPreviewSession(
            client: client,
            serverDisplayName: "Server",
            canPreview: { _ in true }
        )

        session.open(
            request(path: "/tmp/retry.txt"),
            resolvingPathWith: {
                _ = await resolutions.next()
                return "/tmp/retry-origin.txt"
            }
        )
        try await waitUntil("request did not fail") {
            if case .failed = session.state { return true }
            return false
        }
        session.restart()
        try await waitUntil("retry did not become ready") {
            if case .ready = session.state { return true }
            return false
        }

        let resolutionCount = await resolutions.value()
        XCTAssertEqual(resolutionCount, 1)
    }

    func testUnsupportedLocalArtifactProducesTruthfulFailure() async throws {
        let tempRoot = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let client = filePreviewClient { path in
            try Self.makeResource(path: path, in: tempRoot, contents: Data([0x00, 0xFF, 0x01]))
        }
        let session = TerminalPreviewSession(
            client: client,
            serverDisplayName: "Server",
            canPreview: { _ in false }
        )

        open(path: "/tmp/unknown.bin", in: session)
        try await waitUntil("unsupported result did not fail") {
            if case .failed = session.state { return true }
            return false
        }

        guard case .failed(let candidate, let message) = session.state else {
            return XCTFail("expected unsupported failure")
        }
        XCTAssertEqual(candidate.remotePath, "/tmp/unknown.bin")
        XCTAssertEqual(message, TerminalPreviewFileError.unsupported.localizedDescription)
    }

    /// The sheet's header names the folder of the file on show.
    func testCurrentDirectoryIsTheFilesFolder() async throws {
        let tempRoot = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let client = filePreviewClient { path in try Self.makeResource(path: path, in: tempRoot) }
        let session = TerminalPreviewSession(client: client, serverDisplayName: "Server", canPreview: { _ in true })
        XCTAssertNil(session.currentDirectory)

        session.open(request(path: "notes/todo.txt"), resolvingPathWith: { "/srv/app/notes/todo.txt" })
        XCTAssertEqual(session.currentDirectory, "notes", "before the path resolves, the folder as printed")
        try await waitUntil("file did not open") {
            if case .ready = session.state { return true }
            return false
        }
        XCTAssertEqual(session.currentDirectory, "/srv/app/notes")
        session.close()
        XCTAssertNil(session.currentDirectory)
    }

    /// Text shows as itself in the terminal's font, whatever Quick Look makes of it.
    /// A web address shows in the drawer's web view: nothing is resolved or downloaded from the server.
    func testAWebAddressOpensWithoutTheServer() async throws {
        let client = filePreviewClient { _ in
            XCTFail("a web address downloads nothing")
            throw CancellationError()
        }
        let session = TerminalPreviewSession(client: client, serverDisplayName: "Server", canPreview: { _ in true })
        let match = try XCTUnwrap(
            TerminalWebLink.match(at: .init(row: 0, column: 2), rows: ["https://example.com/a?b=1"], columns: 40)
        )
        session.open(TerminalPreviewCandidate(web: match), resolvingPathWith: {
            XCTFail("a web address resolves no path")
            return ""
        })
        try await waitUntil("the address did not open") {
            if case .ready(_, .web(match)) = session.state { return true }
            return false
        }
        XCTAssertEqual(session.currentCandidate?.filename, "example.com")
        XCTAssertNil(session.currentDirectory)
        guard case .ready(_, let resource) = session.state else { return XCTFail("ready") }
        XCTAssertEqual(resource.shareURL, match.url)
    }

    func testTextFileShowsAsText() async throws {
        let tempRoot = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let client = filePreviewClient { path in
            try Self.makeResource(path: path, in: tempRoot, contents: Data("let x = 1\n".utf8))
        }
        let session = TerminalPreviewSession(client: client, serverDisplayName: "Server", canPreview: { _ in false })

        open(path: "/src/Thing.swift", in: session)
        try await waitUntil("text did not open") {
            if case .ready = session.state { return true }
            return false
        }
        guard case .ready(_, .text(let file, let text)) = session.state else {
            return XCTFail("expected text, got \(session.state)")
        }
        XCTAssertEqual(text, TerminalPreviewText(text: "let x = 1\n", isTruncated: false))
        XCTAssertEqual(file.url.lastPathComponent, "Thing.swift")
        XCTAssertEqual(session.currentDirectory, "/src")
    }

    func testAFolderUnderHomeShowsAsATildeAndHomeIsAskedOnce() async throws {
        let tempRoot = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let asks = LockedCounter()
        let client = TerminalPreviewClient(
            loadFile: { path in try Self.makeResource(path: path, in: tempRoot) },
            openStaticHTML: { _ in throw PreviewTestError.failed },
            homeDirectory: {
                asks.increment()
                return "/home/dev"
            }
        )
        let session = TerminalPreviewSession(client: client, serverDisplayName: "Server", canPreview: { _ in true })

        open(path: "/home/dev/src/app/main.swift", in: session)
        try await waitUntil("home was not looked up", timeout: .seconds(5)) { session.homeDirectory != nil }
        XCTAssertEqual(session.displayDirectory, "~/src/app")
        open(path: "/etc/hosts", in: session)
        try await waitUntil("second file did not open") {
            guard case .ready(let candidate, _) = session.state else { return false }
            return candidate.remotePath == "/etc/hosts"
        }
        XCTAssertEqual(session.displayDirectory, "/etc", "a folder outside home shows in full")
        XCTAssertEqual(asks.value, 1)
    }

    /// A `~/` path opens in the home directory the session already knows: tapping several asks the server once.
    func testATildePathTakesTheKnownHome() async throws {
        let tempRoot = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let asks = LockedCounter()
        let loaded = LockedStrings()
        let client = TerminalPreviewClient(
            loadFile: { path in
                loaded.append(path)
                return try Self.makeResource(path: path, in: tempRoot)
            },
            openStaticHTML: { _ in throw PreviewTestError.failed },
            homeDirectory: {
                asks.increment()
                return "/home/dev"
            }
        )
        let session = TerminalPreviewSession(client: client, serverDisplayName: "Server", canPreview: { _ in true })

        for (index, path) in ["~/notes.txt", "~/src/main.swift", "~/notes.txt"].enumerated() {
            open(path: path, in: session)
            try await waitUntil("\(path) did not open") {
                guard case .ready = session.state else { return false }
                return loaded.values.count == index + 1
            }
        }
        XCTAssertEqual(loaded.values, ["/home/dev/notes.txt", "/home/dev/src/main.swift", "/home/dev/notes.txt"])
        XCTAssertEqual(asks.value, 1, "the home directory is asked for once")
        XCTAssertEqual(session.homeDirectory, "/home/dev")
    }

    /// A preview that fails to load is logged at error with what was tapped and the error's type and code, never
    /// its path or description, which can name it.
    func testAFailedPreviewIsLoggedWithItsKindAndErrorAlone() async throws {
        let sink = TestLogSink()
        let client = filePreviewClient { _ in throw PreviewTestError.failed }
        let session = TerminalPreviewSession(
            client: client,
            serverDisplayName: "Server",
            canPreview: { _ in true },
            logger: sink.logger
        )

        open(path: "/home/dev/secret-plans.txt", in: session)
        // Run first, it shares the main actor with the host app's own launch.
        try await waitUntil("the preview did not fail", timeout: .seconds(5)) {
            if case .failed = session.state { return true }
            return false
        }

        let lines = sink.lines("preview.loadFailed")
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(sink.contains("error", "terminal", "preview.loadFailed"))
        XCTAssertTrue(lines[0].contains("kind=file"), lines[0])
        XCTAssertTrue(lines[0].contains("error_type=PreviewTestError"), lines[0])
        XCTAssertTrue(lines[0].contains("error_code=0"), lines[0])
        XCTAssertFalse(lines[0].contains("secret-plans"), lines[0])
    }

    /// The server's home that can't be found is logged at error, with the error's type and code alone.
    func testAHomeThatCantBeFoundIsLoggedAtError() async throws {
        let sink = TestLogSink()
        let tempRoot = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let client = TerminalPreviewClient(
            loadFile: { path in try Self.makeResource(path: path, in: tempRoot) },
            openStaticHTML: { _ in throw PreviewTestError.failed },
            homeDirectory: { throw PreviewTestError.failed }
        )
        let session = TerminalPreviewSession(
            client: client,
            serverDisplayName: "Server",
            canPreview: { _ in true },
            logger: sink.logger
        )

        open(path: "/home/dev/src/app/main.swift", in: session)
        try await waitUntil("the home lookup was not logged", timeout: .seconds(5)) {
            !sink.lines("preview.homeDirectoryFailed").isEmpty
        }
        let line = try XCTUnwrap(sink.lines("preview.homeDirectoryFailed").first)
        XCTAssertTrue(sink.contains("error", "terminal", "preview.homeDirectoryFailed"))
        XCTAssertTrue(line.contains("error_type=PreviewTestError"), line)
    }

    /// A `~/` path opens in the server's home, never in the pane's current directory.
    func testAHomePathOpensInTheServersHome() async throws {
        let tempRoot = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let loaded = LockedPaths()
        let client = TerminalPreviewClient(
            loadFile: { path in
                loaded.append(path)
                return try Self.makeResource(path: path, in: tempRoot)
            },
            openStaticHTML: { _ in throw PreviewTestError.failed },
            homeDirectory: { "/home/dev" }
        )
        let session = TerminalPreviewSession(client: client, serverDisplayName: "Server", canPreview: { _ in true })
        let candidate = try XCTUnwrap(TerminalPreviewCandidate(selection: "~/scratch/mocks/mock.png"))
        session.open(candidate, resolvingPathWith: { "/home/dev/project/scratch/mocks/mock.png" })
        try await waitUntil("the home path did not open", timeout: .seconds(5)) {
            if case .ready = session.state { return true }
            return false
        }
        XCTAssertEqual(loaded.values, ["/home/dev/scratch/mocks/mock.png"])
        XCTAssertEqual(session.currentDirectory, "/home/dev/scratch/mocks")
    }

    /// With no home to resolve it in, a `~/` path fails with a reason instead of opening somewhere else.
    func testAHomePathWithNoHomeFails() async throws {
        let client = TerminalPreviewClient(
            loadFile: { _ in throw PreviewTestError.failed },
            openStaticHTML: { _ in throw PreviewTestError.failed }
        )
        let session = TerminalPreviewSession(client: client, serverDisplayName: "Server", canPreview: { _ in true })
        session.open(try XCTUnwrap(TerminalPreviewCandidate(selection: "~/a.md")), resolvingPathWith: { "/cwd/a.md" })
        try await waitUntil("the home path did not fail", timeout: .seconds(5)) {
            if case .failed(_, let reason) = session.state {
                return reason == TerminalPreviewPathError.invalidHomeDirectory.localizedDescription
            }
            return false
        }
    }

    private final class LockedPaths: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: [String] = []
        func append(_ path: String) { lock.lock(); paths.append(path); lock.unlock() }
        var values: [String] { lock.lock(); defer { lock.unlock() }; return paths }
    }

    /// A preview the server refused says why in words, never as Citadel's raw status error.
    func testAnSFTPRefusalReadsAsWords() {
        XCTAssertEqual(TerminalPreviewFailureMessage.text(forSFTPStatus: 2), "No such file on the server.")
        XCTAssertEqual(TerminalPreviewFailureMessage.text(forSFTPStatus: 3), "You don't have permission to open this file.")
        XCTAssertEqual(TerminalPreviewFailureMessage.text(forSFTPStatus: 4), "Couldn't open this file.")
        XCTAssertEqual(
            TerminalPreviewFailureMessage.text(for: NSError(domain: "Citadel.SFTPMessage.Status", code: 1)),
            "Couldn't open this file."
        )
        XCTAssertEqual(
            TerminalPreviewFailureMessage.text(for: TerminalPreviewFileError.unsupported),
            TerminalPreviewFileError.unsupported.localizedDescription
        )
    }

    func testAbbreviationOnlyTakesWholeFolders() {
        XCTAssertEqual(TerminalPreviewSession.abbreviated("/home/dev", home: "/home/dev"), "~")
        XCTAssertEqual(TerminalPreviewSession.abbreviated("/home/dev/a", home: "/home/dev/"), "~/a")
        XCTAssertEqual(TerminalPreviewSession.abbreviated("/home/devx/a", home: "/home/dev"), "/home/devx/a")
        XCTAssertEqual(TerminalPreviewSession.abbreviated("/a/b", home: nil), "/a/b")
        XCTAssertEqual(TerminalPreviewSession.abbreviated("/a/b", home: "/"), "/a/b")
    }

    private final class LockedStrings: @unchecked Sendable {
        private let lock = NSLock()
        private var strings: [String] = []
        var values: [String] { lock.withLock { strings } }
        func append(_ string: String) { lock.withLock { strings.append(string) } }
    }

    private final class LockedCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func increment() { lock.withLock { count += 1 } }
    }

    private func request(path: String) -> TerminalPreviewCandidate {
        TerminalPreviewCandidate(selection: path)!
    }

    private func filePreviewClient(
        load: @escaping @Sendable (String) async throws -> TerminalPreviewFileResource
    ) -> TerminalPreviewClient {
        TerminalPreviewClient(
            loadFile: load,
            openStaticHTML: { _ in throw PreviewTestError.failed }
        )
    }

    private func open(path: String, in session: TerminalPreviewSession) {
        let candidate = request(path: path)
        session.open(candidate, resolvingPathWith: { path })
    }

    private func makeTempRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(
            "TerminalPreviewSessionTests-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    nonisolated private static func makeResource(
        path: String,
        in root: URL,
        contents: Data = Data("preview".utf8)
    ) throws -> TerminalPreviewFileResource {
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let url = directory.appendingPathComponent(
            URL(fileURLWithPath: path).lastPathComponent
        )
        try contents.write(to: url)
        return TerminalPreviewFileResource(url: url, directoryURL: directory)
    }
}

private enum PreviewTestError: Error {
    case failed
}

private actor PreviewAttemptCounter {
    private var attempts = 0

    func next() -> Int {
        attempts += 1
        return attempts
    }

    func value() -> Int {
        attempts
    }
}

@MainActor
private func waitUntil(
    _ message: String,
    timeout: Duration = .seconds(1),
    condition: @escaping @MainActor () -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !condition() {
        if clock.now >= deadline {
            XCTFail(message)
            return
        }
        try await Task.sleep(for: .milliseconds(10))
    }
}

final class TerminalPreviewWebLoadFailureTests: XCTestCase {
    /// A page that fails to load is logged at error with the error's domain and code; never the address, which its
    /// description and user info carry. A load cancelled by the next one isn't logged.
    func testAFailedPageIsLoggedAtErrorWithItsDomainAndCodeAlone() {
        let sink = TestLogSink()
        let failure = NSError(
            domain: NSURLErrorDomain,
            code: NSURLErrorCannotFindHost,
            userInfo: [NSURLErrorFailingURLStringErrorKey: "https://private.example/token"]
        )

        TerminalPreviewWebLoadFailure.log(failure, logger: sink.logger)
        TerminalPreviewWebLoadFailure.log(
            NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled),
            logger: sink.logger
        )

        let lines = sink.lines("preview.webLoadFailed")
        XCTAssertEqual(lines.count, 1)
        XCTAssertTrue(sink.contains("error", "terminal", "preview.webLoadFailed"))
        XCTAssertTrue(lines[0].hasSuffix("error_domain=\(NSURLErrorDomain) error_code=\(NSURLErrorCannotFindHost)"), lines[0])
        XCTAssertFalse(lines[0].contains("private.example"), lines[0])
    }
}
