import Foundation
import XCTest

@testable import VoiceMux

@MainActor
final class TmuxWindowSplitMemoryTests: XCTestCase {
    private let suiteName = "io.github.brock8503.voicemux.tests.tmuxWindowSplit"

    override func tearDown() {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testAWorkspaceNeverSeenHasNoSplit() {
        XCTAssertNil(TmuxWindowSplitMemory(defaults: nil).isSplit(workspaceID: UUID()))
    }

    /// The next launch's memory reads what this one kept, for each workspace alone.
    func testTheSplitLastSeenOutlivesTheLaunch() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let zoomed = UUID()
        let split = UUID()
        let memory = TmuxWindowSplitMemory(defaults: defaults)
        memory.remember(false, workspaceID: zoomed)
        memory.remember(true, workspaceID: split)
        memory.remember(true, workspaceID: zoomed)
        memory.remember(false, workspaceID: zoomed)

        let next = TmuxWindowSplitMemory(defaults: defaults)
        XCTAssertEqual(next.isSplit(workspaceID: zoomed), false)
        XCTAssertEqual(next.isSplit(workspaceID: split), true)
        XCTAssertNil(next.isSplit(workspaceID: UUID()))
    }

    /// A UI test's seed is every workspace's until the workspace is seen.
    func testASeedGoesUntilTheWorkspaceIsSeen() {
        let memory = TmuxWindowSplitMemory(defaults: nil, seeded: false)
        let workspace = UUID()
        XCTAssertEqual(memory.isSplit(workspaceID: workspace), false)
        memory.remember(true, workspaceID: workspace)
        XCTAssertEqual(memory.isSplit(workspaceID: workspace), true)
    }
}
