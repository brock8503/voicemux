import Foundation
import XCTest

@testable import VoiceMux

/// A program in tmux sends a kitty image once, through passthrough, and tmux keeps none of it. After a reconnect
/// the placeholder cells come back with the pane's capture but the image doesn't, unless the new client takes the
/// uploads the old client kept.
@MainActor
final class TmuxKittyImageCarryTests: TmuxControllerTestCase {
    static let window = windowRecord(
        id: 0, active: true, paneID: 0, layout: "b7dd,83x44,0,0,0", visibleLayout: "b7dd,83x44,0,0,0",
        name: "window-0"
    )

    /// A one-pixel virtual placement (U=1) of image 7, wrapped for tmux passthrough as kitty-img sends it.
    static let upload = "\u{1b}Ptmux;\u{1b}\u{1b}_Ga=T,U=1,i=7,q=2,f=24,s=1,v=1;AAAA\u{1b}\u{1b}\\\u{1b}\\"

    /// `bytes` as tmux writes them in `%output`: control characters and backslashes as three-digit octal.
    static func controlEscaped(_ text: String) -> String {
        text.utf8.map { byte in
            byte < 0x20 || byte == UInt8(ascii: "\\")
                ? "\\" + String(byte, radix: 8).leftPad(to: 3)
                : String(UnicodeScalar(byte))
        }.joined()
    }

    func testAReconnectsNewClientTakesTheOldClientsKittyUploads() async throws {
        let old = try await readyController(listWindowsBody: Self.window, expectedPaneCount: 1)
        old.controller.pump(Data("%output %0 \(Self.controlEscaped(Self.upload))\n".utf8))
        await drain(old.controller)

        let store = VoiceMuxLogger.shared.store
        store.clear()
        _ = try await hydratingController(
            listWindowsBody: Self.window,
            expectedPaneCount: 1,
            kittyImageSource: old.controller
        )

        store.flush()
        let log = store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
        let carried = log.split(separator: "\n").first { $0.contains(" kittyImages.carried ") }.map(String.init)
        XCTAssertTrue(carried?.contains(" info reconnect kittyImages.carried images=1 bytes=") == true, log)
    }

    /// A reconnect of a session that wasn't on screen (a tap after a drop in the background) stops the old runtime
    /// at once, well before the new client exists: the old client waits for it instead of being freed.
    func testAnOldControllerStoppedBeforeTheNewOneConnectsStillGivesItsUploads() async throws {
        let old = try await uploadedController()
        let store = clearedLog()
        _ = try await hydratingController(
            listWindowsBody: Self.window, expectedPaneCount: 1, kittyImageSource: old.controller,
            beforeStart: { [self] in
                await shutDown(old.controller)
                XCTAssertTrue(old.controller.isKeepingClientForSuccessorForTesting)
            }
        )
        XCTAssertTrue(carriedOne(line("kittyImages.carried", in: store), hops: 0), log(store))
        await drain(old.controller)
        XCTAssertFalse(old.controller.isKeepingClientForSuccessorForTesting, "the carry frees the old client")
    }

    /// A reconnect that replaced one still connecting (the app went to the background mid-attempt) takes the
    /// uploads from the controller before it, which the one in between never got to take.
    func testAReconnectOverAnAttemptThatNeverConnectedTakesTheUploadsBeforeIt() async throws {
        let old = try await uploadedController()
        let unconnected = TmuxSessionController(callbacks: .init(), kittyImageSource: old.controller)
        let store = clearedLog()
        _ = try await hydratingController(
            listWindowsBody: Self.window, expectedPaneCount: 1, kittyImageSource: unconnected,
            beforeStart: { [self] in
                await shutDown(old.controller)
                await shutDown(unconnected)
            }
        )
        XCTAssertTrue(carriedOne(line("kittyImages.carried", in: store), hops: 1), log(store))
        await drain(unconnected)
        await drain(old.controller)
        XCTAssertFalse(old.controller.isKeepingClientForSuccessorForTesting)
    }

    /// Another tmux server (restarted, so its panes are numbered from the start again) could show a different
    /// picture under the same id in a pane of the same id: nothing is carried.
    func testAReconnectToAnotherServerTakesNoUploads() async throws {
        let old = try await uploadedController()
        let store = clearedLog()
        let restarted = TmuxServerIdentity(serverPID: 101, sessionID: 42, sessionCreated: 1_765_000_000)
        _ = try await hydratingController(
            listWindowsBody: Self.window, expectedPaneCount: 1, kittyImageSource: old.controller,
            serverIdentity: restarted
        )
        XCTAssertNil(line("kittyImages.carried", in: store), log(store))
        XCTAssertEqual(line("kittyImages.carrySkipped", in: store)?.hasSuffix(" reason=server_changed hops=0"), true, log(store))
    }

    /// Without the server's identity on either side nothing is carried: a wrong picture is worse than none.
    func testAReconnectThatCantNameItsServerTakesNoUploads() async throws {
        let old = try await uploadedController()
        let store = clearedLog()
        _ = try await hydratingController(
            listWindowsBody: Self.window, expectedPaneCount: 1, kittyImageSource: old.controller, serverIdentity: nil
        )
        XCTAssertEqual(line("kittyImages.carrySkipped", in: store)?.hasSuffix(" reason=server_unknown hops=0"), true, log(store))
    }

    /// A kept client is freed once no successor came for it within the limit, and the late one says why it took none.
    func testAKeptClientIsFreedAfterItsLimit() async throws {
        let old = try await uploadedController(kittyDonorHoldLimit: .milliseconds(50))
        let store = clearedLog()
        _ = try await hydratingController(
            listWindowsBody: Self.window, expectedPaneCount: 1, kittyImageSource: old.controller,
            beforeStart: { [self] in
                await shutDown(old.controller)
                try? await Task.sleep(for: .milliseconds(300))
                XCTAssertFalse(old.controller.isKeepingClientForSuccessorForTesting)
            }
        )
        XCTAssertNotNil(line("kittyImages.donorExpired", in: store), log(store))
        XCTAssertEqual(line("kittyImages.carrySkipped", in: store)?.hasSuffix(" reason=source_freed hops=0"), true, log(store))
    }

    /// A successor that ends without connecting lets go of the client kept for it.
    func testASuccessorThatEndsUnconnectedFreesTheKeptClient() async throws {
        let old = try await uploadedController()
        let successor = TmuxSessionController(callbacks: .init(), kittyImageSource: old.controller)
        await shutDown(old.controller)
        XCTAssertTrue(old.controller.isKeepingClientForSuccessorForTesting)
        await shutDown(successor)
        await drain(old.controller)
        XCTAssertFalse(old.controller.isKeepingClientForSuccessorForTesting)
    }

    /// `line` says one upload was carried, `hops` controllers back.
    private func carriedOne(_ line: String?, hops: Int) -> Bool {
        guard let line else { return false }
        return line.contains(" info reconnect kittyImages.carried images=1 bytes=") && line.hasSuffix(" hops=\(hops)")
    }

    private func uploadedController(
        kittyDonorHoldLimit: DispatchTimeInterval = TmuxSessionController.defaultKittyDonorHoldLimit
    ) async throws -> ReadyControllerHarness {
        let old = try await readyController(
            listWindowsBody: Self.window, expectedPaneCount: 1, kittyDonorHoldLimit: kittyDonorHoldLimit
        )
        old.controller.pump(Data("%output %0 \(Self.controlEscaped(Self.upload))\n".utf8))
        await drain(old.controller)
        return old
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

    /// The first log line of `event`.
    private func line(_ event: String, in store: VoiceMuxLogStore) -> String? {
        log(store).split(separator: "\n").first { $0.contains(" \(event)") }.map(String.init)
    }

    func testAFirstConnectTakesNoImages() async throws {
        let store = VoiceMuxLogger.shared.store
        store.clear()
        _ = try await hydratingController(listWindowsBody: Self.window, expectedPaneCount: 1)
        store.flush()
        let log = store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
        XCTAssertFalse(log.contains("kittyImages."), log)
    }
}

private extension String {
    func leftPad(to width: Int) -> String {
        String(repeating: "0", count: max(0, width - count)) + self
    }
}
