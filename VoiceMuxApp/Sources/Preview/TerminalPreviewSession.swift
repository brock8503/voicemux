import Foundation
import QuickLook

@MainActor
final class TerminalPreviewSession: ObservableObject {
    typealias PathResolver = @Sendable () async throws -> String

    enum State {
        case idle
        case loading(TerminalPreviewCandidate)
        case ready(TerminalPreviewCandidate, TerminalPreviewResource)
        case failed(TerminalPreviewCandidate, String)
    }

    @Published private(set) var state: State = .idle

    private let client: TerminalPreviewClient?
    let serverDisplayName: String
    private let canPreview: @MainActor @Sendable (URL) -> Bool
    private let logger: VoiceMuxLogger
    private var requestGeneration: UInt = 0
    private var task: Task<Void, Never>?
    private var pathResolver: PathResolver?
    private var resolvedRemotePath: String?
    /// The server user's home directory, asked once per session, for showing folders as `~/…`.
    @Published private(set) var homeDirectory: String?
    /// The question to the server for its home directory, shared by the folder display and a `~/` path's load;
    /// dropped when it fails, so the next preview asks again.
    private var homeDirectoryAsk: Task<String?, any Error>?

    init(
        client: TerminalPreviewClient?,
        serverDisplayName: String,
        canPreview: @escaping @MainActor @Sendable (URL) -> Bool = {
            QLPreviewController.canPreview($0 as NSURL)
        },
        logger: VoiceMuxLogger = .shared
    ) {
        self.client = client
        self.serverDisplayName = serverDisplayName
        self.canPreview = canPreview
        self.logger = logger
    }

    deinit {
        task?.cancel()
        homeDirectoryAsk?.cancel()
    }

    var isPresented: Bool {
        if case .idle = state { return false }
        return true
    }

    var canOpenPreview: Bool {
        client != nil
    }

    var currentCandidate: TerminalPreviewCandidate? {
        switch state {
        case .idle:
            nil
        case .loading(let candidate),
             .ready(let candidate, _),
             .failed(let candidate, _):
            candidate
        }
    }

    /// The folder of the file on show, as the server names it: the resolved path once known, else the path as
    /// printed.
    var currentDirectory: String? {
        guard let path = resolvedRemotePath ?? currentCandidate?.remotePath else { return nil }
        let directory = (path as NSString).deletingLastPathComponent
        return directory.isEmpty ? nil : directory
    }

    /// `currentDirectory` as a shell shows it: under the home directory as `~/…`, else in full.
    var displayDirectory: String? {
        currentDirectory.map { Self.abbreviated($0, home: homeDirectory) }
    }

    static func abbreviated(_ path: String, home: String?) -> String {
        guard let home, home.hasPrefix("/"), home != "/" else { return path }
        let base = home.hasSuffix("/") ? String(home.dropLast()) : home
        if path == base { return "~" }
        guard path.hasPrefix(base + "/") else { return path }
        return "~" + path.dropFirst(base.count)
    }

    /// The home directory a `~/` path resolves in: the one known, else the answer to the question already asked.
    nonisolated private static func home(
        known: String?,
        asked: Task<String?, any Error>?,
        client: TerminalPreviewClient
    ) async throws -> String {
        if let known { return known }
        if let asked { return try await asked.value ?? "" }
        return try await client.homeDirectory() ?? ""
    }

    /// Asks the server for its home directory, once while the answer stands; without it, folders show in full. Nil
    /// once the home directory is known.
    @discardableResult
    private func lookUpHomeDirectory(client: TerminalPreviewClient) -> Task<String?, any Error>? {
        guard homeDirectory == nil else { return nil }
        if let ask = homeDirectoryAsk { return ask }
        let ask = Task { try await client.homeDirectory() }
        homeDirectoryAsk = ask
        Task { [weak self, logger] in
            do {
                let home = try await ask.value
                self?.homeDirectory = home
            } catch is CancellationError {
                self?.homeDirectoryAsk = nil
            } catch {
                self?.homeDirectoryAsk = nil
                // The error's type and code alone: its description can carry the server's reply, a path.
                logger.log(.error, .terminal, "preview.homeDirectoryFailed", pairs: Self.errorFields(error))
            }
        }
        return ask
    }

    func open(
        _ candidate: TerminalPreviewCandidate,
        resolvingPathWith resolver: @escaping PathResolver
    ) {
        guard let client else { return }
        task?.cancel()
        releaseReadyResource()
        requestGeneration &+= 1
        pathResolver = resolver
        resolvedRemotePath = nil
        if candidate.path != nil { lookUpHomeDirectory(client: client) }
        startLoading(candidate, resolvingPathWith: resolver, client: client)
    }

    func restart() {
        guard let client, let currentCandidate, let pathResolver else { return }
        task?.cancel()
        releaseReadyResource()
        requestGeneration &+= 1
        let resolver = resolvedRemotePath.map { remotePath in
            { @Sendable in remotePath }
        } ?? pathResolver
        startLoading(currentCandidate, resolvingPathWith: resolver, client: client)
    }

    func close() {
        task?.cancel()
        task = nil
        releaseReadyResource()
        pathResolver = nil
        resolvedRemotePath = nil
        requestGeneration &+= 1
        state = .idle
    }

    private func startLoading(
        _ candidate: TerminalPreviewCandidate,
        resolvingPathWith resolver: @escaping PathResolver,
        client: TerminalPreviewClient
    ) {
        let activeGeneration = requestGeneration
        state = .loading(candidate)
        // A `~/` path takes the home directory already known, else the answer to the one question asked for it.
        let knownHome = homeDirectory
        let homeAsk = knownHome == nil && candidate.path.map({ if case .home = $0 { true } else { false } }) == true
            ? lookUpHomeDirectory(client: client)
            : nil
        task = Task.detached(priority: .userInitiated) { [weak self] in
            var resolvedRemotePath: String?
            let result: Result<TerminalPreviewResource, Error>
            do {
                let resource: TerminalPreviewResource
                switch candidate.target {
                case .localhost(let target):
                    resource = try await client.openLiveWeb(target)
                case .web(let match):
                    resource = .web(match)
                case .file(let path):
                    let remotePath = if case .home = path {
                        try path.resolved(home: try await Self.home(known: knownHome, asked: homeAsk, client: client))
                    } else {
                        try await resolver()
                    }
                    resolvedRemotePath = remotePath
                    try Task.checkCancellation()
                    resource = try await client.load(remotePath: remotePath).classified()
                }
                try Task.checkCancellation()
                result = .success(resource)
            } catch is CancellationError {
                return
            } catch {
                result = .failure(error)
            }
            await self?.finish(
                result,
                candidate: candidate,
                generation: activeGeneration,
                resolvedRemotePath: resolvedRemotePath
            )
        }
    }

    private func finish(
        _ result: Result<TerminalPreviewResource, Error>,
        candidate: TerminalPreviewCandidate,
        generation: UInt,
        resolvedRemotePath: String?
    ) {
        guard requestGeneration == generation else { return }
        task = nil
        if let resolvedRemotePath {
            self.resolvedRemotePath = resolvedRemotePath
        }
        switch result {
        case .success(let resource):
            switch resource {
            case .file(let file) where !canPreview(file.url):
                state = .failed(
                    candidate,
                    TerminalPreviewFileError.unsupported.localizedDescription
                )
            default:
                state = .ready(candidate, resource)
            }
        case .failure(let error):
            logger.log(
                .error,
                .terminal,
                "preview.loadFailed",
                pairs: [("kind", Self.kind(of: candidate))] + Self.errorFields(error)
            )
            state = .failed(candidate, TerminalPreviewFailureMessage.text(for: error))
        }
    }

    /// What was tapped, without its path or address.
    private static func kind(of candidate: TerminalPreviewCandidate) -> String {
        switch candidate.target {
        case .file: "file"
        case .localhost: "localhost"
        case .web: "web"
        }
    }

    /// An error's type and code, which name no path, address or file content, as its description can.
    private nonisolated static func errorFields(_ error: any Error) -> [(String, String)] {
        [("error_type", "\(type(of: error))"), ("error_code", "\((error as NSError).code)")]
    }

    private var readyResource: TerminalPreviewResource? {
        guard case .ready(_, let resource) = state else { return nil }
        return resource
    }

    private func releaseReadyResource() {
        readyResource?.close()
    }
}
