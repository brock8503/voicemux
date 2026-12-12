import XCTest
@testable import VoiceMux

/// A shortcut or a send alias the user tapped that couldn't go out says so in a toast, by its name; a key or an
/// alias the composer is busy for stays a log line.
@MainActor
final class InputSurfaceItemFailureToastTests: XCTestCase {
    private let toasts = VoiceMuxToastQueue(announce: { _ in })

    private func runner(textTakes: Bool = false) -> InputSurfaceItemRunner {
        InputSurfaceItemRunner(
            finishDraft: { _ in true },
            toggleModifier: { _ in true },
            sendToolbarKey: { _ in false },
            clearModifiers: {},
            sendText: { _, _ in textTakes },
            sendKey: { _, _ in textTakes },
            isComposerSubmitting: { false },
            insertIntoComposer: { _ in },
            didRun: {},
            autoSubmitBoundary: { true },
            toasts: toasts
        )
    }

    private func waitForToast() async {
        for _ in 0..<200 where toasts.current == nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func testAShortcutThatCouldNotBeSentIsAToastByItsTitle() async {
        let shortcut = Shortcut(
            collection: ShortcutCollectionID(rawValue: "mine"), title: "Review",
            sequence: .text("x", submit: false), sortIndex: 0
        )
        let item = InputSurfaceItem(
            id: "shortcut.0", label: "Review", symbol: nil, origin: .builtIn, action: .shortcut(shortcut)
        )
        runner().run(item)
        await waitForToast()
        XCTAssertEqual(toasts.current?.message, "Couldn’t run “Review”")
        XCTAssertEqual(toasts.current?.severity, .error)
    }

    func testASendAliasThatCouldNotBeSentIsAToastByItsLabel() async {
        let alias = TmuxAlias(
            name: "deploy", label: "Deploy", symbol: nil, hint: nil, action: .send([.text("x")]), sourceText: "x"
        )
        let item = InputSurfaceItem(
            id: "alias.deploy.0", label: "Deploy", symbol: nil, origin: .tmux, action: .alias(alias)
        )
        runner().run(item)
        await waitForToast()
        XCTAssertEqual(toasts.current?.message, "Couldn’t run “Deploy”")
    }

    func testAKeyThatWasRefusedStaysALogLine() async {
        let item = InputSurfaceItem(
            id: "key.pageUp.0", label: "PgUp", symbol: nil, origin: .builtIn, action: .key(.pageUp)
        )
        runner().run(item)
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(toasts.current)
    }
}
