@testable import VoiceMux
import XCTest

/// The full wizard's Done page after every step was skipped: each row says so and points at Settings, and with no
/// server connected the primary button is Done, which closes the wizard.
@MainActor
final class SetupDonePageTests: XCTestCase {
    private var defaults: UserDefaults!
    private var store: SetupProgressStore!

    override func setUp() async throws {
        try await super.setUp()
        defaults = UserDefaults(suiteName: "SetupDonePageTests")
        defaults.removePersistentDomain(forName: "SetupDonePageTests")
        store = SetupProgressStore(defaults: defaults)
    }

    private func everyStepSkipped() -> SetupRun {
        let steps = SetupStepID.fullOrder.map { FakeSetupStep($0, title: $0 == .voice ? "Voice" : nil) }
        let run = SetupRun(kind: .firstLaunch, steps: steps, progress: store)
        run.start()
        for _ in steps { run.skipStep() }
        return run
    }

    func testASkippedStepsRowSaysSoAndPointsAtSettings() {
        let run = everyStepSkipped()
        XCTAssertEqual(run.position, .done)
        let rows = SetupDonePage.rows(for: run)
        XCTAssertEqual(rows.map(\.id), SetupStepID.fullOrder)
        XCTAssertTrue(rows.allSatisfy { !$0.isDone })
        XCTAssertEqual(rows.first { $0.id == .voice }?.text, "Voice skipped · in Settings any time")
    }

    func testWithNoServerConnectedDoneClosesTheWizard() {
        let run = everyStepSkipped()
        let page = SetupDonePage.page(run: run) { _ in XCTFail("opened a server") }
        XCTAssertEqual(page.identifier, "setup.page.done")
        XCTAssertEqual(page.primary.title, "Done")
        XCTAssertFalse(run.isClosed)
        page.primary.action()
        XCTAssertTrue(run.isClosed)
    }
}
