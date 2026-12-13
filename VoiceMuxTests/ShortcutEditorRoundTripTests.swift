@testable import VoiceMux
import XCTest

/// The shortcut and collection editors hand back what they were given when nothing is changed: every built-in, and
/// custom ones of each kind. Pinned before the editors became Forms, so the rebuild can't change a saved value.
final class ShortcutEditorRoundTripTests: XCTestCase {
    private func starterSnapshot() -> ShortcutStoreSnapshot {
        var snapshot = ShortcutStoreSnapshot()
        snapshot.installMissingCollections(StarterShortcuts.collections)
        snapshot.installMissingStarters(StarterShortcuts.all)
        return snapshot
    }

    private let custom = ShortcutCollection(
        id: ShortcutCollectionID(rawValue: "custom.tests"), title: "Mine", icon: .system("hammer"), sortIndex: 5
    )

    private func customShortcuts() -> [Shortcut] {
        [
            Shortcut(
                collection: custom.id, title: "Deploy", hint: "ship it", sequence: .text("make deploy ", submit: false),
                sortIndex: 3, isHidden: true
            ),
            Shortcut(collection: custom.id, title: "Quit", sequence: .control("d"), sortIndex: 4),
            Shortcut(
                collection: custom.id, title: "Word left", sequence: .key(.arrowLeft, modifiers: [.option, .shift]),
                sortIndex: 7
            ),
            Shortcut(collection: custom.id, title: "Tab", sequence: .key(.tab, modifiers: []), sortIndex: 8)
        ]
    }

    func testEveryBuiltInSavesUnchanged() {
        let snapshot = starterSnapshot()
        XCTAssertFalse(snapshot.shortcuts.isEmpty)
        for shortcut in snapshot.shortcuts {
            let request = ShortcutEditorRequest.edit(shortcut, snapshot: snapshot)
            XCTAssertEqual(ShortcutEditorDraft(request: request).shortcut(for: request), shortcut, shortcut.title)
        }
    }

    func testCustomShortcutsSaveUnchanged() {
        var snapshot = starterSnapshot()
        snapshot.collections.append(custom)
        snapshot.shortcuts += customShortcuts()
        for shortcut in customShortcuts() {
            let request = ShortcutEditorRequest.edit(shortcut, snapshot: snapshot)
            XCTAssertEqual(ShortcutEditorDraft(request: request).shortcut(for: request), shortcut, shortcut.title)
        }
    }

    func testMovingToAnotherCollectionTakesItsNextPlace() {
        var snapshot = starterSnapshot()
        snapshot.collections.append(custom)
        snapshot.shortcuts += customShortcuts()
        let shell = snapshot.shortcuts(in: .shell)[0]
        let request = ShortcutEditorRequest.edit(shell, snapshot: snapshot)
        var draft = ShortcutEditorDraft(request: request)
        draft.collection = custom.id
        let moved = draft.shortcut(for: request)
        XCTAssertEqual(moved?.id, shell.id)
        XCTAssertEqual(moved?.collection, custom.id)
        XCTAssertEqual(moved?.sortIndex, 9)
    }

    func testANewShortcutSavesOnlyWithATitleAndAnAction() {
        let snapshot = starterSnapshot()
        let request = ShortcutEditorRequest.new(defaultCollection: .shell, snapshot: snapshot)
        var draft = ShortcutEditorDraft(request: request)
        XCTAssertNil(draft.shortcut(for: request))
        draft.title = "  Hello "
        XCTAssertNil(draft.shortcut(for: request), "no text yet")
        draft.textValue = "echo hi"
        let saved = draft.shortcut(for: request)
        XCTAssertEqual(saved?.title, "Hello")
        XCTAssertNil(saved?.hint)
        XCTAssertEqual(saved?.sequence, .text("echo hi", submit: true))
        XCTAssertEqual(saved?.sortIndex, request.nextSortIndexByCollection[.shell])
        draft.hint = "   "
        XCTAssertNil(draft.shortcut(for: request)?.hint, "a blank hint saves as none")
        draft.mode = .control
        draft.controlValue = "not a control"
        XCTAssertNil(draft.shortcut(for: request))
    }

    func testThePreviewReadsAsThePaletteShowsIt() {
        let snapshot = starterSnapshot()
        let shortcut = customShortcuts()[2]
        let request = ShortcutEditorRequest.edit(shortcut, snapshot: snapshot)
        let preview = ShortcutEditorDraft(request: request).previewText
        XCTAssertEqual(preview, "Opt-Shift-\(ShortcutKey.arrowLeft.displayTitle)")
    }

    func testOnlyTheTitleAndHintAreTypedAsProse() {
        let prose = ShortcutEditorSheet.Field.allCases.filter(\.isProse)
        XCTAssertEqual(prose, [.title, .hint], "the text and control key go to a shell as typed")
    }

    func testEveryCollectionSavesUnchanged() {
        for collection in StarterShortcuts.collections + [custom] {
            let request = ShortcutCollectionEditorRequest.edit(collection)
            let draft = ShortcutCollectionEditorDraft(request: request)
            XCTAssertTrue(draft.canSave, collection.title)
            XCTAssertEqual(draft.collection(for: request), collection, collection.title)
        }
    }

    func testANewCollectionGetsACustomIDAndGoesLast() {
        let request = ShortcutCollectionEditorRequest.new(snapshot: starterSnapshot())
        var draft = ShortcutCollectionEditorDraft(request: request)
        XCTAssertFalse(draft.canSave)
        draft.title = " Mine "
        let saved = draft.collection(for: request)
        XCTAssertTrue(saved.id.rawValue.hasPrefix("custom."))
        XCTAssertEqual(saved.title, "Mine")
        XCTAssertEqual(saved.sortIndex, StarterShortcuts.collections.map(\.sortIndex).max().map { $0 + 1 })
        XCTAssertEqual(saved.icon, .folder)
    }

    func testAnUnknownSymbolCannotBeSaved() {
        var draft = ShortcutCollectionEditorDraft(request: .edit(custom))
        draft.symbolName = "not.a.real.symbol.voicemux"
        XCTAssertFalse(draft.canSave)
        XCTAssertEqual(draft.iconDetailText, "Unknown SF Symbol")
        draft.selectIcon(.folder)
        XCTAssertTrue(draft.canSave)
    }
}
