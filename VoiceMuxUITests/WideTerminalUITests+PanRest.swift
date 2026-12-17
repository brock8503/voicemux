import XCTest

@MainActor
extension WideTerminalUITests {
    /// Reads the pan probe until it holds still across a quarter second inside its range, and returns where it came
    /// to rest; fails with the last two reads if it is still moving after `timeout`. A swipe pans on after the finger
    /// lifts and bounces at the window's edges, so a read straight after it can land mid-glide or past the edge. A
    /// bounce turns back past the edge with almost no speed: two reads there can match in whole points, but the pan
    /// rests only inside `0...maxOffset` (each end rounds on its own, so a resting read is never past its end).
    func waitForPanToRest(
        timeout: TimeInterval = 3, file: StaticString = #filePath, line: UInt = #line
    ) throws -> Pan {
        let probe = app.descendants(matching: .any)["terminal.pan"].firstMatch
        XCTAssertTrue(probe.waitToExist(timeout: 5), "no pan probe", file: file, line: line)
        func read() throws -> Pan {
            let text = try XCTUnwrap(probe.value as? String, "the pan probe has no value", file: file, line: line)
            return try XCTUnwrap(Pan(text), "the pan probe's value: \(text)", file: file, line: line)
        }
        let deadline = Date().addingTimeInterval(timeout)
        var previous = try read()
        var last = previous
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            previous = last
            last = try read()
            let still = last.offset == previous.offset && last.maxOffset == previous.maxOffset
            if still, (0...last.maxOffset).contains(last.offset) { return last }
        }
        XCTFail("the pan never came to rest in \(timeout) s: \(previous), then \(last)", file: file, line: line)
        return last
    }
}
