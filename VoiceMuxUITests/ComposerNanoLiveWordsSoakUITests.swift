import XCTest

/// By hand only (a Soak test, so batches and gates skip it): downloads Cohere Transcribe Nano (about 590 MB) on the
/// simulator, then dictates sentences the system voice speaks at its own pace in place of the microphone
/// (`VOICEMUX_DEBUG_DICTATION_SPEECH`), and checks Nano's words show in the composer while it speaks, not only at
/// Stop. Run with `m4run.sh submit voice <ref> --video VoiceMuxUITests/ComposerNanoLiveWordsSoakUITests`.
final class ComposerNanoLiveWordsSoakUITests: VoiceMuxUITestCase {
    static let speech = "Open a new window for the build. Then run the focused tests on the simulator, "
        + "and tell me when they pass."

    func testSoakNanoShowsWordsWhileYouSpeak() {
        app.launchEnvironment["VOICEMUX_DEBUG_DICTATION_SPEECH"] = Self.speech
        launchSeededSimulatorTerminal(attachesTmux: false)
        downloadNano()

        let composerToggle = app.buttons["terminal.composer.toggle"]
        XCTAssertTrue(composerToggle.waitForExistence(timeout: 5))
        composerToggle.tap()
        let mic = app.buttons["terminal.composer.mic"]
        XCTAssertTrue(mic.waitForExistence(timeout: 3))
        mic.tap()
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["Allow"]
        if allow.waitForExistence(timeout: 10) { allow.tap() }

        let live = app.descendants(matching: .any)["terminal.composer.dictation.live"]
        let stop = app.buttons["terminal.composer.dictation.stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 30), "dictation didn't start")
        let someWords = NSPredicate(format: "value CONTAINS[c] 'window'")
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation(for: someWords, evaluatedWith: live)], timeout: 30), .completed,
            "no words showed while speaking"
        )
        XCTAssertTrue(stop.exists, "the words came only after Stop")
        attach("speaking")
        let laterWords = NSPredicate(format: "value CONTAINS[c] 'simulator'")
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation(for: laterWords, evaluatedWith: live)], timeout: 30), .completed,
            "the words stopped following the speech"
        )
        XCTAssertTrue(stop.exists, "the later words came only after Stop")
        attach("still speaking")
        RunLoop.current.run(until: Date().addingTimeInterval(4))

        stop.tap()
        XCTAssertTrue(mic.waitForExistence(timeout: 60))
        let field = app.textViews["terminal.composer.field"]
        let final = (field.value as? String) ?? ""
        XCTAssertTrue(final.lowercased().contains("pass"), "the final words are missing the end")
        attach("stopped")
    }

    private func downloadNano() {
        app.buttons["terminal.navigation"].tap()
        let back = app.buttons["terminal.navigation.back"]
        while back.waitToExist(timeout: 1) { back.tap() }
        app.buttons["terminal.navigation.settings"].tap()
        let row = app.buttons["settings.speechModel"]
        XCTAssertTrue(scrollSettings { isTappableInSettings(row) }, "the Speech model row isn't on screen")
        row.tap()
        let nano = app.buttons["settings.speechModel.cohereNano"]
        XCTAssertTrue(nano.waitToExist(timeout: 3))
        nano.tap()
        let progress = app.descendants(matching: .any)["settings.speechModel.cohereNano.progress"]
        let started = Date()
        while progress.exists, Date().timeIntervalSince(started) < 900 {
            RunLoop.current.run(until: Date().addingTimeInterval(5))
        }
        XCTAssertTrue(app.buttons["settings.speechModel.cohereNano.delete"].exists, "Nano isn't downloaded")
        attach("downloaded")
        app.terminate()
        launchSeededSimulatorTerminal(attachesTmux: false)
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
