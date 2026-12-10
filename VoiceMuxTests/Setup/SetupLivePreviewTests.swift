@testable import VoiceMux
import XCTest

@MainActor
final class SetupLivePreviewTests: XCTestCase {
    func testPreviewPartsAreOrderedAndOptional() {
        XCTAssertEqual(SetupPreviewParts.all, [.terminal, .composer, .toolbar, .menu])
        XCTAssertEqual(SetupPreviewParts.allInOrder, [.terminal, .composer, .toolbar, .menu])
        XCTAssertEqual(SetupLivePreview(settings: .default).parts, [.terminal])
        XCTAssertEqual(SetupLivePreview(settings: .default, parts: [.menu, .terminal]).shownParts, [.terminal, .menu])
    }

    /// The menu part draws its own toolbar under the open menu, so with both, only the menu shows.
    func testAToolbarWithTheMenuShowsOnlyTheMenu() {
        XCTAssertEqual(SetupLivePreview(settings: .default, parts: .all).shownParts, [.terminal, .composer, .menu])
        XCTAssertEqual(SetupLivePreview(settings: .default, parts: [.toolbar]).shownParts, [.toolbar])
    }

    func testTheMenuDefaultsToASampleHistory() {
        XCTAssertEqual(SetupLivePreview(settings: .default).menu, .history(["git status", "npm test", "make build"]))
        XCTAssertEqual(SetupPreviewMenu.sample, .history(["git status", "npm test", "make build"]))
    }
}
