import XCTest

/// By hand only: downloads NVIDIA Parakeet Realtime (about 225 MB) on the simulator and checks it transcribes a
/// sentence the system voice speaks, fed in steps as dictation feeds it. Skipped unless `VOICEMUX_SOAK=1` reaches
/// the test runner, so batches and gates never run it.
final class SpeechModelParakeetSoakUITests: VoiceMuxUITestCase {
    /// Every test here downloads about 225 MB: skipped unless asked for, whatever a test's name.
    override func setUpWithError() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["VOICEMUX_SOAK"] == "1", "the Parakeet soak runs only with VOICEMUX_SOAK=1")
        try super.setUpWithError()
    }

    func testSoakParakeetDownloadsAndTranscribesASpokenSentence() {
        app.launchEnvironment["VOICEMUX_DEBUG_SPEECH_PROBE"] = "1"
        launchSeededSimulatorTerminal(attachesTmux: false)
        app.buttons["terminal.navigation"].tap()
        let back = app.buttons["terminal.navigation.back"]
        while back.waitToExist(timeout: 1) { back.tap() }
        app.buttons["terminal.navigation.settings"].tap()
        let row = app.buttons["settings.speechModel"]
        XCTAssertTrue(scrollSettings { isTappableInSettings(row) }, "the Speech model row isn't on screen")
        row.tap()

        let parakeet = app.buttons["settings.speechModel.parakeetRealtime"]
        XCTAssertTrue(parakeet.waitToExist(timeout: 3))
        parakeet.tap()
        attach("downloading")
        let delete = app.buttons["settings.speechModel.parakeetRealtime.delete"]
        let progress = app.descendants(matching: .any)["settings.speechModel.parakeetRealtime.progress"]
        let started = Date()
        while progress.exists, Date().timeIntervalSince(started) < 900 {
            RunLoop.current.run(until: Date().addingTimeInterval(5))
        }
        XCTAssertFalse(app.buttons["settings.speechModel.parakeetRealtime.retry"].exists, "the download failed")
        XCTAssertTrue(delete.exists, "Parakeet isn't downloaded")
        attach("downloaded")
        print("speech-probe download_s=\(Int(Date().timeIntervalSince(started)))")

        let probe = app.buttons["settings.speechModel.probe"]
        XCTAssertTrue(probe.waitToExist(timeout: 3))
        XCTAssertTrue(probe.label.contains("Parakeet"), probe.label)
        probe.tap()
        let result = app.descendants(matching: .any)["settings.speechModel.probe.result"]
        let heard = NSPredicate(format: "value BEGINSWITH 'heard:' OR value BEGINSWITH 'failed:'")
        XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: heard, evaluatedWith: result)], timeout: 600), .completed)
        let value = (result.value as? String) ?? ""
        print("speech-probe result=\(value)")
        attach("transcribed")
        XCTAssertTrue(value.lowercased().contains("simulator"), value)

        delete.tap()
        app.buttons["Delete"].firstMatch.tap()
        let appleSelected = expectation(
            for: NSPredicate(format: "isSelected == true"), evaluatedWith: app.buttons["settings.speechModel.apple"]
        )
        XCTAssertEqual(XCTWaiter.wait(for: [appleSelected], timeout: 5), .completed, "deleting didn't pick Apple")
        attach("deleted")
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
