import XCTest

/// By hand only (a Soak test, so batches and gates skip it): downloads Cohere Transcribe Nano (about 590 MB) on the
/// simulator and checks it transcribes a sentence the system voice speaks. Run with
/// `m4run.sh submit voice <ref> VoiceMuxUITests/ComposerSpeechModelProbeSoakUITests`.
final class ComposerSpeechModelProbeSoakUITests: VoiceMuxUITestCase {
    func testSoakNanoDownloadsAndTranscribesASpokenSentence() {
        app.launchEnvironment["VOICEMUX_DEBUG_SPEECH_PROBE"] = "1"
        launchSeededSimulatorTerminal(attachesTmux: false)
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
        attach("downloading")
        let delete = app.buttons["settings.speechModel.cohereNano.delete"]
        let progress = app.descendants(matching: .any)["settings.speechModel.cohereNano.progress"]
        let started = Date()
        while progress.exists, Date().timeIntervalSince(started) < 900 {
            RunLoop.current.run(until: Date().addingTimeInterval(5))
        }
        XCTAssertFalse(app.buttons["settings.speechModel.cohereNano.retry"].exists, "the download failed")
        XCTAssertTrue(delete.exists, "Nano isn't downloaded")
        attach("downloaded")
        print("speech-probe download_s=\(Int(Date().timeIntervalSince(started)))")

        let probe = app.buttons["settings.speechModel.probe"]
        XCTAssertTrue(probe.waitToExist(timeout: 3))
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
        XCTAssertEqual(XCTWaiter.wait(for: [appleSelected], timeout: 5), .completed, "deleting Nano didn't pick Apple")
        attach("deleted")
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
