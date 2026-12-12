import XCTest

/// The terminal screen's body runs again for each state change the keyboard's show or hide makes, and each run is
/// main-thread time in the turn the keyboard is coming up. A change that nothing on screen shows shouldn't cost one.
/// The fewest runs over three rounds is counted, so an unrelated update in one round doesn't fail the test.
final class KeyboardShowBodyEvaluationUITests: VoiceMuxUITestCase {
    func testTheKeyboardShowAndHideRunTheScreenBodyAsFewTimesAsTheyNeed() {
        launchSeededSimulatorTerminal()
        let keyboardButton = app.buttons["terminal.keyboard"]
        XCTAssertTrue(keyboardButton.waitForExistence(timeout: 10))
        if app.keyboards.firstMatch.exists {
            keyboardButton.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        }

        var shows: [Int] = []
        var hides: [Int] = []
        for _ in 0..<3 {
            let beforeShow = settledBodyEvaluations()
            keyboardButton.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the keyboard didn't come up")
            let afterShow = settledBodyEvaluations()
            keyboardButton.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "the keyboard didn't go away")
            let afterHide = settledBodyEvaluations()
            shows.append(afterShow - beforeShow)
            hides.append(afterHide - afterShow)
        }

        // On main before this test: 4 a show (the tap, the responder, the frame change, the transition's end) and
        // 6 a hide (the same, the frame change's second notification and the UI tests' hide count).
        XCTAssertLessThanOrEqual(shows.min() ?? .max, 3, "body runs a show: \(shows)")
        XCTAssertLessThanOrEqual(hides.min() ?? .max, 4, "body runs a hide: \(hides)")
    }

    /// The screen's body runs so far, once they have stopped changing for a second.
    private func settledBodyEvaluations(timeout: TimeInterval = 10) -> Int {
        let marker = app.descendants(matching: .any)["terminal.perf.bodyEvals"].firstMatch
        XCTAssertTrue(marker.waitForExistence(timeout: 5), "no body evaluation probe")
        let deadline = Date().addingTimeInterval(timeout)
        var last = evaluations(in: marker)
        var stableSince = Date()
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            let now = evaluations(in: marker)
            if now != last {
                last = now
                stableSince = Date()
            } else if Date().timeIntervalSince(stableSince) >= 1 {
                return now
            }
        }
        XCTFail("the screen's body kept running for \(timeout) s")
        return last
    }

    private func evaluations(in marker: XCUIElement) -> Int {
        let value = marker.value as? String ?? ""
        let field = value.split(separator: ";").first { $0.hasPrefix("evals=") }
        return field.flatMap { Int($0.dropFirst("evals=".count)) } ?? -1
    }
}
