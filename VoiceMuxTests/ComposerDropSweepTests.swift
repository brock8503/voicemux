import UniformTypeIdentifiers
import XCTest
@testable import VoiceMux

/// A draft keeps only a bookmark to a dropped file's copy and lives only as long as the app does, so copies from
/// this launch stay however old they are, and copies from earlier launches are swept.
@MainActor
final class ComposerDropSweepTests: XCTestCase {
    private func droppedCopy(madeAgo age: TimeInterval) async throws -> URL {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(for: .pdf, visibility: .all) { completion in
            completion(Data("x".utf8), nil)
            return nil
        }
        provider.suggestedName = "Report"
        let loaded = await GhosttyComposerDropItems.loadFile(provider)
        let copy = try XCTUnwrap(loaded)
        var folder = copy.deletingLastPathComponent()
        var values = URLResourceValues()
        values.creationDate = Date().addingTimeInterval(-age)
        try folder.setResourceValues(values)
        return copy
    }

    func testADropFromThisLaunchStaysInTheDraftHoweverOld() async throws {
        let copy = try await droppedCopy(madeAgo: 2 * 3600)
        GhosttyComposerDropItems.sweepEarlierLaunchDrops(launchedAt: Date().addingTimeInterval(-3 * 3600))
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))
    }

    func testADropFromAnEarlierLaunchIsSwept() async throws {
        let copy = try await droppedCopy(madeAgo: 4 * 3600)
        GhosttyComposerDropItems.sweepEarlierLaunchDrops(launchedAt: Date().addingTimeInterval(-3 * 3600))
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
    }
}
