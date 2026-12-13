import Foundation
import XCTest

@testable import VoiceMux

/// The session is renamed while the link is down, so tmux's `%session-renamed` never reaches the app, and the
/// reconnect asks for the old name. It falls back to the session's id, only for the same server and session the last
/// client attached to (its pid and the session's creation time as well), and the app takes the name it attached under.
@MainActor
final class TmuxRenamedWhileDownTests: XCTestCase {
    private static let server = TmuxServerIdentity(serverPID: 4242, sessionID: 42, sessionCreated: 1_765_000_000)

    func testAReattachFallsBackToTheSameSessionByItsIDWhenItsNameIsGone() throws {
        let command = SSHTmuxControlCommandBuilder.controlSessionCommand(
            tmuxExecutable: "tmux", sessionName: "base", opening: .attach, initialViewport: .default,
            renamedFrom: Self.server
        )

        let fallback = #"target="=$session"; if ! "$resolved" has-session -t "$target" 2> /dev/null && [ "#
            + ##""$("$resolved" display-message -p -t "$(printf %b "$3"):" "#{pid} #{session_created}""##
            + #" 2> /dev/null)" = "$(printf %b "$4")" ]; then target=$(printf %b "$3"); fi; "#
        let found = try XCTUnwrap(command.range(of: fallback))
        let identity = try XCTUnwrap(command.range(of: #"display-message -p -t "$target:" "voicemux-tmux-server"#))
        let attach = try XCTUnwrap(command.range(of: #"exec "$resolved" -u -C attach-session -t "$target"'"#))
        XCTAssertLessThan(found.lowerBound, identity.lowerBound)
        XCTAssertLessThan(identity.lowerBound, attach.lowerBound)
        XCTAssertTrue(command.hasSuffix(
            " \(RemoteShellArgument.octalEncoded("base")) \(RemoteShellArgument.octalEncoded("$42"))"
                + " \(RemoteShellArgument.octalEncoded("4242 1765000000"))"
        ))
        let plain = SSHTmuxControlCommandBuilder.controlSessionCommand(
            tmuxExecutable: "tmux", sessionName: "base", opening: .attach, initialViewport: .default
        )
        XCTAssertEqual(
            command.filter { $0 == "'" }.count, plain.filter { $0 == "'" }.count + 4,
            "only the two quoted arguments add quotes; the script stays in its single quotes"
        )
    }

    /// Restart makes the session again by its name; nothing falls back.
    func testCreatingTheSessionNeverFallsBack() {
        let command = SSHTmuxControlCommandBuilder.controlSessionCommand(
            tmuxExecutable: "tmux", sessionName: "base", opening: .create, initialViewport: .default,
            renamedFrom: Self.server
        )
        XCTAssertFalse(command.contains("has-session"))
        XCTAssertEqual(command, SSHTmuxControlCommandBuilder.controlSessionCommand(
            tmuxExecutable: "tmux", sessionName: "base", opening: .create, initialViewport: .default
        ))
    }

    /// A reconnect replaced before it attached leaves the server to the one before it.
    func testTheLastAttachedServerIsFoundPastAReconnectThatNeverAttached() {
        let attached = TmuxSessionController(callbacks: .init())
        attached.madeClient = true
        attached.attachedServer = Self.server
        let neverAttached = TmuxSessionController(callbacks: .init(), kittyImageSource: attached)
        let current = TmuxSessionController(callbacks: .init(), kittyImageSource: neverAttached)

        XCTAssertEqual(current.lastAttachedServer(), Self.server)
        XCTAssertNil(attached.lastAttachedServer(), "a first attach has nothing to fall back to")
    }

    func testTheLinkGivesTheTransportTheLastAttachedServerBeforeItStarts() async throws {
        let runtime = try GhosttyKitRuntime()
        let attached = TmuxSessionController(callbacks: .init())
        attached.madeClient = true
        attached.attachedServer = Self.server
        let controller = TmuxSessionController(callbacks: .init(), kittyImageSource: attached)
        let transport = ReattachRecordingTransport()
        let link = TmuxSessionLink(controller: controller, transport: transport)

        try await link.start(viewport: .default)

        let events = await transport.events
        XCTAssertEqual(events, ["reattach $42", "start"])
        await link.stop()
        await withCheckedContinuation { continuation in controller.shutdown { continuation.resume() } }
        withExtendedLifetime(runtime) {}
    }

    func testTheSessionsNameAtTheAttachIsTakenWhenItIsNotTheOneAskedFor() {
        let model = makeModel(sessionName: "base")
        var names: [String] = []
        model.onSessionRenamed = { names.append($0) }

        model.attached(underName: "base")
        model.attached(underName: "base-moved")

        XCTAssertEqual(names, ["base-moved"])
    }

    private func makeModel(sessionName: String) -> TmuxScreenModel {
        let server = SavedServer(displayName: "Build Host", host: "build.example.test", username: "builder")
        let target = SessionTarget(
            server: server,
            workspace: SavedWorkspace(serverID: server.id, sessionName: sessionName),
            sshAuth: .password(
                username: server.username, password: "secret", identityID: server.identityID,
                displayLabel: server.displayName
            )
        )
        return TmuxScreenModel(
            target: target, sessionInstanceID: UUID(), transportFactory: { _ in ReattachRecordingTransport() },
            onRuntimeStateChange: { _ in }
        )
    }
}

private actor ReattachRecordingTransport: TmuxControlTransport, TmuxControlTransportReattaching {
    nonisolated let receivedBytes: AsyncThrowingStream<Data, Error>
    private let continuation: AsyncThrowingStream<Data, Error>.Continuation
    private(set) var events: [String] = []

    init() {
        (receivedBytes, continuation) = AsyncThrowingStream.makeStream()
    }

    func reattach(byIDIfRenamed server: TmuxServerIdentity) {
        events.append("reattach $\(server.sessionID)")
    }

    func start(initialViewport: TmuxControlViewport?) async throws {
        events.append("start")
    }

    func send(_ data: Data) async throws {}

    func close(disposition: TmuxControlTransportCloseDisposition) async {
        continuation.finish()
    }
}
