import Foundation
import XCTest

@testable import VoiceMux

/// tmux keeps no kitty upload, so after a relaunch a pane's capture brings back only a picture's placeholder cells.
/// The controller keeps each upload on the phone (`KittyImageDiskCache`) as the pane's output brings it, and puts
/// one back for a pane that shows it missing, from the same tmux server and session only.
@MainActor
final class TmuxKittyImageRestoreTests: TmuxControllerTestCase {
    private var cacheDirectory: URL!
    private var cache: KittyImageDiskCache!

    override func setUp() async throws {
        try await super.setUp()
        cacheDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KittyImageRestoreTests-\(UUID().uuidString)", isDirectory: true)
        cache = KittyImageDiskCache(directory: cacheDirectory)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: cacheDirectory)
        try await super.tearDown()
    }

    private let serverID = UUID()
    private var keeping: TmuxSessionController.KittyImageKeeping {
        .init(cache: cache, serverID: serverID, host: "example.test:22")
    }

    private func scope(_ server: TmuxServerIdentity = TmuxControllerTestCase.server) -> KittyImageCacheScope {
        KittyImageCacheScope(serverID: serverID, host: "example.test:22", server: server)
    }

    private static var uploadLine: String {
        "%output %0 \(TmuxKittyImageCarryTests.controlEscaped(TmuxKittyImageCarryTests.upload))\n"
    }

    func testAPanesUploadIsKeptOnThePhone() async throws {
        let first = try await keptController()
        first.controller.pump(Data(Self.uploadLine.utf8))
        await drain(first.controller)
        XCTAssertEqual(cache.savedUpload(imageID: 7, pane: TmuxPaneID(rawValue: 0), scope: scope())?.payloads.count, 1)
    }

    func testAProgramDeletingItsPicturesForgetsTheKeptCopies() async throws {
        let first = try await keptController()
        first.controller.pump(Data(Self.uploadLine.utf8))
        let deleteAll = "\u{1b}Ptmux;\u{1b}\u{1b}_Ga=d,d=A,q=2\u{1b}\u{1b}\\\u{1b}\\"
        first.controller.pump(Data("%output %0 \(TmuxKittyImageCarryTests.controlEscaped(deleteAll))\n".utf8))
        await drain(first.controller)
        XCTAssertNil(cache.savedUpload(imageID: 7, pane: TmuxPaneID(rawValue: 0), scope: scope()))
    }

    /// tmux drops a paused pane's output until it recaptures it: an upload the pause cut keeps nothing, and the copy
    /// kept before stays, rather than the cut upload's first and last chunks taking its place.
    func testAnUploadCutByAPauseIsNotKept() async throws {
        let first = try await keptController()
        first.controller.pump(Data(Self.uploadLine.utf8))
        func line(_ passthrough: String) -> String {
            "%output %0 \(TmuxKittyImageCarryTests.controlEscaped(passthrough))\n"
        }
        let opening = "\u{1b}Ptmux;\u{1b}\u{1b}_Ga=T,U=1,i=7,q=2,f=24,s=1,v=2,m=1;AAAA\u{1b}\u{1b}\\\u{1b}\\"
        let closing = "\u{1b}Ptmux;\u{1b}\u{1b}_Gm=0;AAAA\u{1b}\u{1b}\\\u{1b}\\"
        first.controller.pump(Data((line(opening) + "%pause %0\n" + line(closing)).utf8))
        await drain(first.controller)

        let kept = try XCTUnwrap(cache.savedUpload(imageID: 7, pane: TmuxPaneID(rawValue: 0), scope: scope()))
        XCTAssertEqual(kept.payloads.count, 1, "the copy from before the pause")
    }

    /// A relaunch: a new controller of the same tmux server and session puts the kept upload back, and its client
    /// then holds it as one the program sent (a later reconnect carries it).
    func testARelaunchedControllerPutsTheKeptPictureBack() async throws {
        let first = try await keptController()
        first.controller.pump(Data(Self.uploadLine.utf8))
        await drain(first.controller)
        await shutDown(first.controller)

        let relaunched = try await keptController()
        let store = clearedLog()
        let unrestored = await restore([7], in: relaunched.controller)
        XCTAssertEqual(unrestored, [])
        let restored = line("kittyImages.restoredFromDisk", in: store)
        XCTAssertTrue(restored?.contains(" images=1 bytes=") == true, log(store))
        XCTAssertTrue(restored?.hasSuffix(" pane=0") == true, log(store))

        let carryStore = clearedLog()
        _ = try await hydratingController(
            listWindowsBody: TmuxKittyImageCarryTests.window, expectedPaneCount: 1,
            kittyImageSource: relaunched.controller
        )
        let carried = line("kittyImages.carried", in: carryStore)
        XCTAssertTrue(carried?.contains(" images=1 bytes=") == true, log(carryStore))
    }

    func testAPictureWithNoKeptCopyIsLeftMissing() async throws {
        let relaunched = try await keptController()
        let store = clearedLog()
        let unrestored = await restore([9], in: relaunched.controller)
        XCTAssertEqual(unrestored, [9])
        XCTAssertTrue(line("kittyImages.restoreSkipped", in: store)?.contains(" reason=not_saved images=1 pane=0") == true, log(store))
        XCTAssertNil(line("kittyImages.restoredFromDisk", in: store))
    }

    /// Another tmux server's pane 0 may have shown a different picture 7: its copy is never put back.
    func testAnotherServersKeptPictureIsNotPutBack() async throws {
        let first = try await keptController()
        first.controller.pump(Data(Self.uploadLine.utf8))
        await drain(first.controller)
        await shutDown(first.controller)

        let restarted = TmuxServerIdentity(serverPID: 101, sessionID: 42, sessionCreated: 1_765_000_500)
        let other = try await keptController(server: restarted)
        let unrestored = await restore([7], in: other.controller)
        XCTAssertEqual(unrestored, [7])
    }

    func testAControllerThatCantNameItsServerPutsNothingBack() async throws {
        let unknown = try await keptController(server: nil)
        let store = clearedLog()
        let unrestored = await restore([7], in: unknown.controller)
        XCTAssertEqual(unrestored, [7])
        XCTAssertTrue(line("kittyImages.restoreSkipped", in: store)?.contains(" reason=server_unknown") == true, log(store))
    }

    /// A kept upload goes in as tmux's own lines, never inside one of them: a line still arriving is held back until
    /// its end (`TmuxPassthroughFilter`), so the picture goes in before it and the line follows whole.
    func testAKeptPictureGoesInBetweenTmuxsLines() async throws {
        let first = try await keptController()
        first.controller.pump(Data(Self.uploadLine.utf8))
        await drain(first.controller)
        await shutDown(first.controller)

        let relaunched = try await keptController()
        relaunched.controller.pump(Data("%output %0 half a li".utf8))
        await drain(relaunched.controller)
        let store = clearedLog()
        let unrestored = await restore([7], in: relaunched.controller)
        XCTAssertEqual(unrestored, [])
        XCTAssertNotNil(line("kittyImages.restoredFromDisk", in: store), log(store))

        relaunched.controller.pump(Data("ne\n".utf8))
        await drain(relaunched.controller)
        XCTAssertNil(line("client.failed", in: store), log(store))
    }

    /// A restore asked for while the pane's own upload is half through waits for its end: fed between the halves,
    /// both pictures were lost. The client then holds both, as a reconnect's carry shows.
    func testAKeptPictureWaitsForThePanesOwnUploadToFinish() async throws {
        let first = try await keptController()
        first.controller.pump(Data(Self.uploadLine.utf8))
        await drain(first.controller)
        await shutDown(first.controller)

        let relaunched = try await keptController()
        let other = "\u{1b}Ptmux;\u{1b}\u{1b}_Ga=T,U=1,i=5,q=2,f=24,s=1,v=1;AA"
        relaunched.controller.pump(Data("%output %0 \(TmuxKittyImageCarryTests.controlEscaped(other))\n".utf8))
        await drain(relaunched.controller)
        let store = clearedLog()
        let reported = Reported()
        let restored = expectation(description: "restored")
        relaunched.controller.restoreKittyImages([7], pane: TmuxPaneID(rawValue: 0)) { reported.ids = $0; restored.fulfill() }
        await drain(relaunched.controller)
        XCTAssertNil(line("kittyImages.restoredFromDisk", in: store), "fed inside the pane's upload: \(log(store))")
        XCTAssertNil(reported.ids, "reported back before it was fed")

        let end = "AA\u{1b}\u{1b}\\\u{1b}\\"
        relaunched.controller.pump(Data("%output %0 \(TmuxKittyImageCarryTests.controlEscaped(end))\n".utf8))
        await drain(relaunched.controller)
        await fulfillment(of: [restored], timeout: 5)
        XCTAssertEqual(reported.ids, [])
        XCTAssertNotNil(line("kittyImages.restoredFromDisk", in: store), log(store))
        XCTAssertNil(line("client.failed", in: store), log(store))

        let carryStore = clearedLog()
        _ = try await hydratingController(
            listWindowsBody: TmuxKittyImageCarryTests.window, expectedPaneCount: 1,
            kittyImageSource: relaunched.controller
        )
        XCTAssertTrue(line("kittyImages.carried", in: carryStore)?.contains(" images=2 ") == true, log(carryStore))
    }

    /// A restore still waiting when the controller shuts down brings nothing back, and says so.
    func testAWaitingRestoreIsReportedMissingWhenTheControllerShutsDown() async throws {
        let first = try await keptController()
        first.controller.pump(Data(Self.uploadLine.utf8))
        await drain(first.controller)
        await shutDown(first.controller)

        let relaunched = try await keptController()
        relaunched.controller.pump(Data("%output %0 \(TmuxKittyImageCarryTests.controlEscaped("\u{1b}Ptmux;\u{1b}\u{1b}_Ga=T,i=5;AA"))\n".utf8))
        await drain(relaunched.controller)
        let reported = Reported()
        let done = expectation(description: "reported")
        relaunched.controller.restoreKittyImages([7, 9], pane: TmuxPaneID(rawValue: 0)) { reported.ids = $0; done.fulfill() }
        await drain(relaunched.controller)
        XCTAssertNil(reported.ids)
        await shutDown(relaunched.controller)
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(reported.ids, [7, 9])
    }

    // MARK: Helpers

    private final class Reported: @unchecked Sendable {
        var ids: Set<UInt32>?
    }

    private func keptController(
        server: TmuxServerIdentity? = TmuxControllerTestCase.server
    ) async throws -> ReadyControllerHarness {
        try await readyController(
            listWindowsBody: TmuxKittyImageCarryTests.window, expectedPaneCount: 1,
            kittyImageKeeping: keeping, serverIdentity: server
        )
    }

    private func restore(_ ids: Set<UInt32>, in controller: TmuxSessionController) async -> Set<UInt32> {
        await withCheckedContinuation { continuation in
            controller.restoreKittyImages(ids, pane: TmuxPaneID(rawValue: 0)) { continuation.resume(returning: $0) }
        }
    }

    private func clearedLog() -> VoiceMuxLogStore {
        let store = VoiceMuxLogger.shared.store
        store.clear()
        return store
    }

    private func log(_ store: VoiceMuxLogStore) -> String {
        store.flush()
        return store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
    }

    private func line(_ event: String, in store: VoiceMuxLogStore) -> String? {
        log(store).split(separator: "\n").first { $0.contains(" \(event)") }.map(String.init)
    }
}
