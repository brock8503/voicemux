import XCTest

// Where a rotation's held frame puts a full-screen program's screen.
extension RedrawSmoothnessUITests {
    /// A full-screen program's held picture through a rotation shows its first row where the program's reprint puts
    /// it, so the rows don't jump when the hold lets go. The program's rows end at the followed bottom of a surface
    /// taller than they are, under a band below the top bar, so a picture at the window's top showed them rows away
    /// from the reprint's, two screens overlapping through the fade. Within a row: until the reprint the surface's
    /// rows can be a row from the size tmux ends on (the window still settling), and the fading picture moves to the
    /// reprint's rows as the hold lets go.
    @MainActor
    func testARotationsHeldFullScreenProgramShowsItsFirstRowWhereTheReprintPutsIt() throws {
        try checkHeldFirstRowThroughTurns(redraw: "reprint_on_resize,alternate_after=2", blankLastRow: false)
    }

    /// The same for a program whose last row is blank and whose cursor is at its top, as vim's is once its command
    /// line clears: its screen still ends at its last row, not at its content's, so the picture isn't a row low.
    /// Placed by its content it settled a row low, so its last held place, of three or more, must be within three
    /// quarters of a row.
    @MainActor
    func testARotationsHeldProgramWithABlankLastRowShowsItsFirstRowWhereTheReprintPutsIt() throws {
        try checkHeldFirstRowThroughTurns(
            redraw: "reprint_on_resize,alternate_after=2,alternate_blank_last", blankLastRow: true, settledRows: 0.75
        )
    }

    /// Turns to landscape and back, and fails where the held picture's first row sat more than a row and a half from
    /// the reprint's, or, with `settledRows`, where its last held place sat more than that many rows from it.
    @MainActor
    private func checkHeldFirstRowThroughTurns(redraw: String, blankLastRow: Bool, settledRows: Double? = nil) throws {
        launch(redraw: redraw, scrollback: 100)
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        var report: [String] = []
        var failures: [String] = []
        for (name, orientation) in [("landscape", UIDeviceOrientation.landscapeLeft), ("portrait", .portrait)] {
            // A hold can end before the first read on a fast simulator: such a turn is turned back and tried again.
            var attempt = 0
            var pictureFirstRow = 0.0
            var liveFirstRow = 0.0
            var held = HeldSamples(samples: [], liveCursorY: nil)
            while held.samples.isEmpty, attempt < 3 {
                if attempt > 0 {
                    XCUIDevice.shared.orientation = orientation.isLandscape ? .portrait : .landscapeLeft
                    RunLoop.current.run(until: Date().addingTimeInterval(3))
                }
                attempt += 1
                pictureFirstRow = try screenFirstRow(blankLastRow: blankLastRow)
                held = try sampleHeldCoverage(for: 4, untilHoldEnds: true) {
                    XCUIDevice.shared.orientation = orientation
                }
                // The reprint that ended the hold, before anything else resizes the pane.
                liveFirstRow = try screenFirstRow(blankLastRow: blankLastRow)
                RunLoop.current.run(until: Date().addingTimeInterval(3))
            }
            let cell = max(try readDocument()["cellHeight"] ?? 1, 1)
            report.append(String(format: "\(name): pictureFirstRow=%.1f liveFirstRow=%.1f cell=%.1f",
                                 pictureFirstRow, liveFirstRow, cell))
            report += held.samples.map { "\(name): \($0)" }
            // An app that never turned has no hold to sample: said as the simulator's fault, which the pipeline
            // erases the simulator and retries for.
            guard !held.samples.isEmpty || waitForWindow(wide: orientation.isLandscape, timeout: 0) else {
                return XCTFail("the simulator didn't rotate: the app stayed put after \(attempt) turns to \(name), "
                    + "window \(app.windows.firstMatch.frame)")
            }
            if held.samples.isEmpty { failures.append("\(name): no held frame was sampled in \(attempt) turns") }
            if let jump = held.samples.map({ abs($0.heldY + pictureFirstRow - liveFirstRow) }).max(),
               jump > 1.5 * cell {
                failures.append(String(format: "\(name): the held first row sat %.0f points from the reprint's", jump))
            }
            // The settled place is the last of several samples: a turn's first are a row off for every program
            // (tmux's size a row from its last), and a short hold on a slow host may end after only those.
            if let settledRows, held.samples.count >= 3, let last = held.samples.last,
               abs(last.heldY + pictureFirstRow - liveFirstRow) > settledRows * cell {
                failures.append(String(format: "\(name): the held first row settled %.0f points from the reprint's",
                                       abs(last.heldY + pictureFirstRow - liveFirstRow)))
            }
        }
        let text = report.joined(separator: "\n")
        let attachment = XCTAttachment(string: text)
        attachment.name = "held-alternate-rotation.txt"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertTrue(failures.isEmpty, (failures + [text]).joined(separator: "\n"))
    }

    /// The full-screen program's first row in the pane's surface: its rows end at the content's bottom (a row below
    /// it with `blankLastRow`) and number the viewport's rows (`terminal.pane.rows`' `offset/maxRow/len`).
    @MainActor
    private func screenFirstRow(blankLastRow: Bool) throws -> Double {
        let document = try readDocument()
        let rows = try readRows()
        let cell = try XCTUnwrap(document["cellHeight"], "no cell height")
        let bottom = try XCTUnwrap(document["contentBottom"], "no content bottom") + (blankLastRow ? cell : 0)
        return bottom - Double(rows.length) * cell
    }
}
