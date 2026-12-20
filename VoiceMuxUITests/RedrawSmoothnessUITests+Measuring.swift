import XCTest

extension RedrawSmoothnessUITests {
    /// The baselines record numbers for measuring and assert little: they run only with VOICEMUX_MEAS=1, as
    /// testMeasureSwitchTimes does.
    func skipUnlessMeasuring() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["VOICEMUX_MEAS"] == "1",
            "a redraw baseline runs only with VOICEMUX_MEAS=1"
        )
    }
}
