import XCTest

// Where a rotation's held frame puts the rows the pane showed.
extension RedrawSmoothnessUITests {
    /// The rows the old frame showed, as far as they can be placed in the pane: the held frame is the old surface's
    /// whole picture, and those rows are its band one window tall at the old rise (`offsetY - surfaceY`). During the
    /// hold the picture's top sits at `heldY` in the pane, drawn top-left in a view the new surface's size, so the
    /// band shows where it falls inside both that view and the new window.
    struct HeldCoverage: CustomStringConvertible {
        let oldRise: Double
        let oldWindow: Double
        let oldSurfaceHeight: Double
        let heldY: Double
        let heldHeight: Double
        let newWindow: Double

        /// The band's part in the pane's window, in points.
        var shown: Double {
            let top = max(heldY + oldRise, heldY, 0)
            let bottom = min(heldY + oldRise + oldWindow, heldY + min(heldHeight, oldSurfaceHeight), newWindow)
            return max(0, bottom - top)
        }

        /// `shown` as a share of the rows that could show: the smaller of the two windows.
        var coverage: Double { shown / max(1, min(oldWindow, newWindow)) }

        /// The share of the new window the held picture covers at all: where it doesn't, the live surface, and the
        /// reprint on it, shows through.
        var fill: Double {
            let top = max(heldY, 0)
            let bottom = min(heldY + min(heldHeight, oldSurfaceHeight), newWindow)
            return max(0, bottom - top) / max(1, newWindow)
        }

        /// How far above the new window's bottom the band's last row ends: the rows jump this far when the reprint,
        /// which ends at the bottom, replaces the picture.
        var bottomGap: Double { newWindow - (heldY + oldRise + oldWindow) }

        var description: String {
            String(
                format: "coverage=%.2f fill=%.2f bottomGap=%.0f shown=%.0f oldRise=%.0f oldWindow=%.0f"
                    + " oldSurfaceHeight=%.0f heldY=%.0f heldHeight=%.0f newWindow=%.0f",
                coverage, fill, bottomGap, shown, oldRise, oldWindow, oldSurfaceHeight, heldY, heldHeight, newWindow
            )
        }
    }

    /// While a rotation holds the old frame, the rows the pane showed are what the pane shows: the held picture is
    /// placed so that its shown band covers the new window, as far as the two windows overlap. A held frame pinned
    /// by its top-left corner at the new surface size shows the tall grid's empty top in landscape, and only the top
    /// third of the pane in portrait, while the rows probe still says a frame is held. The picture also covers the
    /// whole window, so no screen of the reprint shows beside it.
    @MainActor
    func testARotationsHeldFrameShowsTheRowsThePaneShowed() throws {
        launch(redraw: "reprint_on_resize", scrollback: 600)
        var report: [String] = []
        var worst: [String: Double] = [:]
        var worstFill: [String: Double] = [:]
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
                samples.append(HeldCoverage(
                    oldRise: (before["offsetY"] ?? 0) - (before["surfaceY"] ?? 0),
                    oldWindow: before["window"] ?? 0,
                    oldSurfaceHeight: before["surfaceHeight"] ?? 0,
                    heldY: during["heldY"] ?? 0,
                    heldHeight: during["surfaceHeight"] ?? 0,
                    newWindow: during["window"] ?? 0
                ))
            }
            RunLoop.current.run(until: end)
            report += samples.map { "\(name): \($0)" }
            XCTAssertFalse(samples.isEmpty, "\(name): no held frame was sampled")
            worst[name] = samples.map(\.coverage).min()
            worstFill[name] = samples.map(\.fill).min()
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
        }
        XCTAssertTrue(failures.isEmpty, (failures + [text]).joined(separator: "\n"))
    }
}
