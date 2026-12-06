import Foundation
import XCTest

@testable import VoiceMux

/// A kitty image upload reaches the pane as a tmux passthrough. When another sequence breaks one, its base64 can
/// show as text; the log says so, with the shape of the bytes around the break but none of their content.
@MainActor
final class TmuxPassthroughLogTests: TmuxControllerTestCase {
    private var wasDetailed = false

    override func setUp() async throws {
        try await super.setUp()
        wasDetailed = VoiceMuxLogSettings.shared.isDetailed
        VoiceMuxLogSettings.shared.setDetailed(true)
        VoiceMuxLogger.shared.store.clear()
    }

    override func tearDown() async throws {
        VoiceMuxLogSettings.shared.setDetailed(wasDetailed)
        try await super.tearDown()
    }

    private func logLines() -> [String] {
        let store = VoiceMuxLogger.shared.store
        store.flush()
        return store.files().map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "" }.joined()
            .split(separator: "\n").map(String.init)
    }

    func testAHydratedPaneLogsItsPassthroughCountsAtDebug() async throws {
        _ = try await readyController(listWindowsBody: TmuxKittyImageCarryTests.window, expectedPaneCount: 1)
        let lines = logLines().filter { $0.contains(" tmux passthrough ") }
        XCTAssertEqual(lines.count, 1, "\(lines)")
        XCTAssertTrue(lines.first?.contains(
            " debug tmux passthrough pane=0 at=hydrated begins=0 ends=0 breaks=0 recaptures_inside=0"
        ) == true, "\(lines)")
    }

    /// The app takes another program's sequence out of the chunk (`TmuxPassthroughFilter`), so the passthrough never
    /// breaks: the log counts what was taken out, never its content.
    func testASequenceInsideAPassthroughIsTakenOutAndLoggedWithoutItsContent() async throws {
        let harness = try await readyController(
            listWindowsBody: TmuxKittyImageCarryTests.window, expectedPaneCount: 1
        )
        // An upload's chunk that a colour change breaks into, then a well-formed one.
        let broken = "\u{1b}Ptmux;\u{1b}\u{1b}_Ga=T,f=100,m=1;U0VDUkVUU0VDUkVU\u{1b}[31mSECRETTEXT"
            + "\u{1b}\u{1b}\\\u{1b}\\"
        harness.controller.pump(Data("%output %0 \(TmuxKittyImageCarryTests.controlEscaped(broken))\n".utf8))
        harness.controller.pump(Data(
            "%output %0 \(TmuxKittyImageCarryTests.controlEscaped(TmuxKittyImageCarryTests.upload))\n".utf8
        ))
        await drain(harness.controller)

        let lines = logLines()
        XCTAssertEqual(lines.filter { $0.contains(" passthrough.broken ") }, [], "\(lines)")
        let cuts = lines.filter { $0.contains(" passthrough.foreignCut ") }
        XCTAssertEqual(cuts.count, 1, "\(lines)")
        XCTAssertTrue(cuts.first?.hasSuffix(" info tmux passthrough.foreignCut pane=0 sequences=1 bytes=5") == true, "\(cuts)")
        for secret in ["SECRET", "U0VD", "a=T", "[31m"] {
            XCTAssertFalse(lines.joined().contains(secret), "\(secret) reached the log: \(lines)")
        }
    }

    func testTheBreakShapeKeepsSequenceNamesAndMasksText() {
        let bytes = Array("ab\u{1b}[31mcd\u{07}\u{1b}\\é".utf8)
        XCTAssertEqual(TmuxSessionController.passthroughBreakShape(bytes), "**\\e[3****\\x07\\e\\**")
    }
}
