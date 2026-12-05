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
