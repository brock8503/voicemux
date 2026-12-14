import XCTest

// Where a rotation's held frame puts the rows the pane showed.
extension RedrawSmoothnessUITests {
    /// The rows the old frame showed, as far as they can be placed in the pane: the held frame is the old surface's
    /// whole picture, and those rows are its band one window tall at the old rise (`offsetY - surfaceY`). During the
    /// hold the picture's top sits at `heldY` in the pane; its pixels show between `shownTop` and `shownBottom`, and
    /// the held view hides the live surface between `coverTop` and `coverBottom` (the probe's `heldShown` and
    /// `heldCover`; a build without them draws the picture top-left in a view the new surface's size). A full-screen
    /// program's screen (`heldAlternate`) shows from its top: its rows are the picture's top band one window tall,
    /// whatever the shell's band was before, and the shell's cursor isn't in it.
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
        /// Which picture the pane held (`heldPicture`); nil from a build without it.
        let picture: Double?
        /// The picture count before the transition (`heldPicture`), so its own picture is the next; nil from a build
        /// that only gave it with a frame held.
        let picturesBefore: Double?
        /// Why the frame was held (`heldCause`: 1 resize, 2 pane switch, 3 anchor search, 4 clear); nil from a build
        /// without it.
        let cause: Double?

        init(before: [String: Double], during: [String: Double]) {
            let alternate = during["heldAlternate"] == 1
            oldRise = alternate ? 0 : (before["offsetY"] ?? 0) - (before["surfaceY"] ?? 0)
            oldWindow = before["window"] ?? 0
            heldY = during["heldY"] ?? 0
            picture = during["heldPicture"]
            picturesBefore = before["heldPicture"]
            cause = during["heldCause"]
            newWindow = during["window"] ?? 0
            cellHeight = during["cellHeight"] ?? 0
            oldCursorBottom = alternate ? nil : before["cursorBottom"].flatMap { $0 >= 0 ? $0 : nil }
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
                    + " shownTop=%.0f shownBottom=%.0f coverTop=%.0f coverBottom=%.0f newWindow=%.0f cell=%.1f"
                    + " picture=%.0f picturesBefore=%.0f cause=%.0f",
                coverage, fill, heldCursorY ?? -1, shown, oldRise, oldWindow, heldY, shownTop, shownBottom, coverTop,
                coverBottom, newWindow, cellHeight, picture ?? -1, picturesBefore ?? -1, cause ?? -1
            )
        }
    }

    /// The held frames one transition brought on, and where the reprint put the cursor once the hold was over.
    struct HeldSamples {
        let samples: [HeldCoverage]
        /// The reprint's cursor bottom in the pane after the hold; nil with no cursor.
        let liveCursorY: Double?
        /// `sampleHeldCoverage(ownPicture:)`: the transition took its picture, and its hold was over before the first
        /// read.
        var missedOwnPicture = false

        /// How far past a row the held cursor sat from the reprint's, at worst: above zero, the rows jump as the
        /// picture goes. Nil with no cursor on either side.
        var worstCursorJump: Double? {
            guard let liveCursorY else { return nil }
            return samples.compactMap { sample in
                sample.heldCursorY.map { abs(liveCursorY - $0) - max(sample.cellHeight, 1) }
            }.max()
        }
    }

    /// The held frames `action` brings on, each placed by `HeldCoverage`: the pane's geometry is read before
    /// `action`, then each read that finds a frame held, until `seconds` have passed or `maxSamples` were taken. A
    /// transition that holds nothing returns none. With `untilHoldEnds`, sampling also stops once a sampled hold has
    /// ended, for transitions whose start is waited for; otherwise the rest of `seconds` is waited out, so the next
    /// transition starts from a settled pane. Sampling also stops at a later hold's picture (`heldPicture`): it holds
    /// the frame on screen when it began, after the transition, which the read from before it doesn't describe (a
    /// zoom's history refill clears the pane, and the clear's hold takes the zoomed frame). With `ownPicture`, only
    /// the first picture taken after `action` is sampled, `action`'s own: where it was gone before the first read
    /// (`HeldSamples.missedOwnPicture`), a later hold's picture isn't taken for it (a rotation's reprint clears the
    /// pane, and the clear's hold takes the turned frame while the turn waits for the app to idle). The reprint's
    /// cursor is read last.
    @MainActor
    func sampleHeldCoverage(
        for seconds: TimeInterval,
        maxSamples: Int = 6,
        untilHoldEnds: Bool = false,
        ownPicture: Bool = false,
        _ action: () -> Void
    ) throws -> HeldSamples {
        let before = try readDocument()
        let own = ownPicture ? before["heldPicture"].map { $0 + 1 } : nil
        action()
        var samples: [HeldCoverage] = []
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, samples.count < maxSamples {
            guard try readRows().isHeld else {
                if untilHoldEnds, !samples.isEmpty { break }
                continue
            }
            let during = try readDocument()
            // The rows probe and the document are two reads: the hold may have ended between them.
            guard (during["heldY"] ?? -1) != -1 else { continue }
            if let first = samples.first?.picture ?? own, during["heldPicture"] != first { break }
            samples.append(HeldCoverage(before: before, during: during))
        }
        if !untilHoldEnds { RunLoop.current.run(until: end) }
        let after = try readDocument()
        let cursorBottom = after["cursorBottom"] ?? -1
        let liveCursorY = cursorBottom < 0 ? nil : cursorBottom + (after["surfaceY"] ?? 0) - (after["offsetY"] ?? 0)
        let missed = own.map { samples.isEmpty && (after["heldPicture"] ?? 0) >= $0 } ?? false
        return HeldSamples(samples: samples, liveCursorY: liveCursorY, missedOwnPicture: missed)
    }

    /// Checks every held frame sampled over `transitions`: each shows at least 90% of the rows that could show, and
    /// covers at least 95% of the pane's window. Where `mustHold`, a transition with no held frame fails too; where
    /// `cursorMustStay`, so does a held cursor more than a row from where the reprint puts it. The numbers are
    /// printed and attached as `held-coverage.txt`; there is one assertion for every check, as the first failure ends
    /// the test, so each transition's numbers show either way.
    @MainActor
    func assertHeldFramesCover(
        _ transitions: [(name: String, held: HeldSamples)],
        mustHold: Bool,
        cursorMustStay: Bool = false,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let report = transitions.flatMap { name, held in
            (held.samples.isEmpty ? ["\(name): no held frame sampled"] : held.samples.map { "\(name): \($0)" })
                + [String(format: "\(name): liveCursorY=%.0f", held.liveCursorY ?? -1)]
        }
        let text = report.joined(separator: "\n")
        print("HeldCoverage:\n\(text)")
        let attachment = XCTAttachment(string: text)
        attachment.name = "held-coverage.txt"
        attachment.lifetime = .keepAlways
        add(attachment)
        var failures: [String] = []
        for (name, held) in transitions {
            if held.samples.isEmpty, mustHold {
                failures.append("\(name): no held frame was sampled"
                    + (held.missedOwnPicture ? " (its own hold was over before the first read)" : ""))
            }
            if let coverage = held.samples.map(\.coverage).min(), coverage < 0.9 {
                failures.append("\(name): the held frame showed too few of the pane's rows")
            }
            if let fill = held.samples.map(\.fill).min(), fill < 0.95 {
                failures.append("\(name): the held frame left the pane's window uncovered")
            }
            if cursorMustStay, let jump = held.worstCursorJump, jump > 0 {
                failures.append("\(name): the cursor's row moved more than a row when the hold let go")
            }
        }
        XCTAssertTrue(failures.isEmpty, (failures + [text]).joined(separator: "\n"), file: file, line: line)
    }

    /// While a rotation holds the old frame, the rows the pane showed are what the pane shows: the held picture is
    /// placed so that its shown band covers the new window, as far as the two windows overlap. A held frame pinned
    /// by its top-left corner at the new surface size shows the tall grid's empty top in landscape, and only the top
    /// third of the pane in portrait, while the rows probe still says a frame is held. The picture also covers the
    /// whole window, so no screen of the reprint shows beside it, and it shows the cursor's row within a row of where
    /// the reprint puts it, so the rows don't jump when it lets go. Only the turn's own picture is judged: when the
    /// app took long enough to idle after the turn that its hold was over before the first read, the pane turns back
    /// and the turn is sampled once more.
    @MainActor
    func testARotationsHeldFrameShowsTheRowsThePaneShowed() throws {
        launch(redraw: "reprint_on_resize", scrollback: 600)
        var transitions: [(name: String, held: HeldSamples)] = []
        let turns = [("landscape", UIDeviceOrientation.landscapeLeft, UIDeviceOrientation.portrait),
                     ("portrait", .portrait, .landscapeLeft)]
        for (name, orientation, back) in turns {
            var held = try sampleHeldCoverage(for: 4, ownPicture: true) { XCUIDevice.shared.orientation = orientation }
            if held.missedOwnPicture {
                print("HeldCoverage: \(name): the turn's hold was over before the first read; turning again")
                XCUIDevice.shared.orientation = back
                RunLoop.current.run(until: Date().addingTimeInterval(4))
                held = try sampleHeldCoverage(for: 4, ownPicture: true) { XCUIDevice.shared.orientation = orientation }
            }
            // An app that never turned has no hold to sample: said as the simulator's fault, which the pipeline
            // erases the simulator and retries for.
            guard !held.samples.isEmpty || waitForWindow(wide: orientation.isLandscape, timeout: 0) else {
                return XCTFail("the simulator didn't rotate: the app stayed put after a turn to \(name), window "
                    + "\(app.windows.firstMatch.frame)")
            }
            transitions.append((name, held))
        }
        assertHeldFramesCover(transitions, mustHold: true, cursorMustStay: true)
    }
}
