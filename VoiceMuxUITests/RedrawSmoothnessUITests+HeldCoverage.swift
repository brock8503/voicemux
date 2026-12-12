import XCTest

// Where a rotation's held frame puts the rows the pane showed.
extension RedrawSmoothnessUITests {
    /// The rows the old frame showed, as far as they can be placed in the pane: the held frame is the old surface's
    /// whole picture, and those rows are its band one window tall at the old rise (`offsetY - surfaceY`). During the
    /// hold the picture's top sits at `heldY` in the pane; its pixels show between `shownTop` and `shownBottom`, and
    /// the held view hides the live surface between `coverTop` and `coverBottom` (the probe's `heldShown` and
    /// `heldCover`; a build without them draws the picture top-left in a view the new surface's size).
    struct HeldCoverage: CustomStringConvertible {
        let oldRise: Double
        let oldWindow: Double
        let heldY: Double
        let shownTop: Double
        let shownBottom: Double
        let coverTop: Double
        let coverBottom: Double
        let newWindow: Double
        let cellHeight: Double
        /// The old frame's cursor bottom, from its surface's top; nil with no cursor.
        let oldCursorBottom: Double?

        init(before: [String: Double], during: [String: Double]) {
            oldRise = (before["offsetY"] ?? 0) - (before["surfaceY"] ?? 0)
            oldWindow = before["window"] ?? 0
            heldY = during["heldY"] ?? 0
            newWindow = during["window"] ?? 0
            cellHeight = during["cellHeight"] ?? 0
            oldCursorBottom = before["cursorBottom"].flatMap { $0 >= 0 ? $0 : nil }
            let clip = heldY + min(during["surfaceHeight"] ?? 0, before["surfaceHeight"] ?? 0)
            shownTop = during["heldShownTop"] ?? heldY
            shownBottom = during["heldShownBottom"] ?? clip
            coverTop = during["heldCoverTop"] ?? shownTop
            coverBottom = during["heldCoverBottom"] ?? shownBottom
        }

        /// The band's part in the pane's window, in points.
        var shown: Double {
            let top = max(heldY + oldRise, shownTop, 0)
            let bottom = min(heldY + oldRise + oldWindow, shownBottom, newWindow)
            return max(0, bottom - top)
        }

        /// `shown` as a share of the rows that could show: the smaller of the two windows.
        var coverage: Double { shown / max(1, min(oldWindow, newWindow)) }

        /// The share of the new window the held view covers: where it doesn't, the live surface, and the reprint on
        /// it, shows through.
        var fill: Double {
            max(0, min(coverBottom, newWindow) - max(coverTop, 0)) / max(1, newWindow)
        }

        /// Where the held picture shows the old cursor's bottom in the pane; nil with no cursor.
        var heldCursorY: Double? { oldCursorBottom.map { heldY + $0 } }

        var description: String {
            String(
                format: "coverage=%.2f fill=%.2f heldCursorY=%.0f shown=%.0f oldRise=%.0f oldWindow=%.0f heldY=%.0f"
                    + " shownTop=%.0f shownBottom=%.0f coverTop=%.0f coverBottom=%.0f newWindow=%.0f cell=%.1f",
                coverage, fill, heldCursorY ?? -1, shown, oldRise, oldWindow, heldY, shownTop, shownBottom, coverTop,
                coverBottom, newWindow, cellHeight
            )
        }
    }

    /// While a rotation holds the old frame, the rows the pane showed are what the pane shows: the held picture is
    /// placed so that its shown band covers the new window, as far as the two windows overlap. A held frame pinned
    /// by its top-left corner at the new surface size shows the tall grid's empty top in landscape, and only the top
    /// third of the pane in portrait, while the rows probe still says a frame is held. The picture also covers the
    /// whole window, so no screen of the reprint shows beside it, and it shows the cursor's row within a row of where
    /// the reprint puts it, so the rows don't jump when it lets go.
    @MainActor
    func testARotationsHeldFrameShowsTheRowsThePaneShowed() throws {
        launch(redraw: "reprint_on_resize", scrollback: 600)
        var report: [String] = []
        var worst: [String: Double] = [:]
        var worstFill: [String: Double] = [:]
        var worstJump: [String: Double] = [:]
        for (name, orientation) in [("landscape", UIDeviceOrientation.landscapeLeft), ("portrait", .portrait)] {
            let before = try readDocument()
            XCUIDevice.shared.orientation = orientation
            var samples: [HeldCoverage] = []
            let end = Date().addingTimeInterval(4)
            while Date() < end, samples.count < 6 {
                guard try readRows().isHeld else { continue }
                let during = try readDocument()
                // The rows probe and the document are two reads: the hold may have ended between them.
                guard (during["heldY"] ?? -1) != -1 else { continue }
                samples.append(HeldCoverage(before: before, during: during))
            }
            RunLoop.current.run(until: end)
            // The reprint's cursor, in the pane, once the hold is over.
            let after = try readDocument()
            let liveCursorY = (after["cursorBottom"] ?? -1) < 0 ? nil
                : (after["cursorBottom"] ?? 0) + (after["surfaceY"] ?? 0) - (after["offsetY"] ?? 0)
            report += samples.map { "\(name): \($0)" }
            report.append(String(format: "\(name): liveCursorY=%.0f", liveCursorY ?? -1))
            XCTAssertFalse(samples.isEmpty, "\(name): no held frame was sampled")
            worst[name] = samples.map(\.coverage).min()
            worstFill[name] = samples.map(\.fill).min()
            // More than a row between the held cursor and the reprint's is the rows jumping as the picture goes.
            if let liveCursorY {
                worstJump[name] = samples.compactMap { sample in
                    sample.heldCursorY.map { abs(liveCursorY - $0) - max(sample.cellHeight, 1) }
                }.max()
            }
        }
        let text = report.joined(separator: "\n")
        print("HeldCoverage:\n\(text)")
        let attachment = XCTAttachment(string: text)
        attachment.name = "held-coverage.txt"
        attachment.lifetime = .keepAlways
        add(attachment)
        // One assertion for every check, as the first failure ends the test: each turn's numbers show either way.
        let failures = worst.sorted(by: { $0.key < $1.key }).compactMap { name, coverage in
            coverage < 0.9 ? "\(name): the held frame showed too few of the pane's rows" : nil
        } + worstFill.sorted(by: { $0.key < $1.key }).compactMap { name, fill in
            fill < 0.95 ? "\(name): the held frame left the pane's window uncovered" : nil
        } + worstJump.sorted(by: { $0.key < $1.key }).compactMap { name, jump in
            jump > 0 ? "\(name): the cursor's row moved more than a row when the hold let go" : nil
        }
        XCTAssertTrue(failures.isEmpty, (failures + [text]).joined(separator: "\n"))
    }
}
