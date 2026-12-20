import UIKit
import XCTest
@testable import VoiceMux

/// The UI tests' held-frame coverage check (RedrawSmoothnessUITests+HeldCoverage), in process: where a held frame
/// puts the rows the pane showed, read from the `terminal.pane.rows` and `terminal.pane.document` probes.
@MainActor
enum HeldCoverageAppProbe {
    /// The rows the old frame showed, as far as they can be placed in the pane: the held frame is the old surface's
    /// whole picture, and those rows are its band one window tall at the old rise (`offsetY - surfaceY`). During the
    /// hold the picture's top sits at `heldY` in the pane; its pixels show between `shownTop` and `shownBottom`, and
    /// the held view hides the live surface between `coverTop` and `coverBottom` (the probe's `heldShown` and
    /// `heldCover`). A full-screen program's screen (`heldAlternate`) shows from its top.
    struct Coverage: CustomStringConvertible {
        let oldRise: Double
        let oldWindow: Double
        let heldY: Double
        let shownTop: Double
        let shownBottom: Double
        let coverTop: Double
        let coverBottom: Double
        let newWindow: Double
        let cellHeight: Double
        /// Which picture the pane held (`heldPicture`).
        let picture: Double?
        /// Why the frame was held (`heldCause`: 1 resize, 2 pane switch, 3 anchor search, 4 clear).
        let cause: Double?

        init(before: [String: Double], during: [String: Double]) {
            let alternate = during["heldAlternate"] == 1
            oldRise = alternate ? 0 : (before["offsetY"] ?? 0) - (before["surfaceY"] ?? 0)
            oldWindow = before["window"] ?? 0
            heldY = during["heldY"] ?? 0
            picture = during["heldPicture"]
            cause = during["heldCause"]
            newWindow = during["window"] ?? 0
            cellHeight = during["cellHeight"] ?? 0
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

        /// The share of the new window the held view covers: where it doesn't, the live surface shows through.
        var fill: Double {
            max(0, min(coverBottom, newWindow) - max(coverTop, 0)) / max(1, newWindow)
        }

        var description: String {
            String(
                format: "coverage=%.2f fill=%.2f shown=%.0f oldRise=%.0f oldWindow=%.0f heldY=%.0f shownTop=%.0f"
                    + " shownBottom=%.0f coverTop=%.0f coverBottom=%.0f newWindow=%.0f cell=%.1f picture=%.0f"
                    + " cause=%.0f",
                coverage, fill, shown, oldRise, oldWindow, heldY, shownTop, shownBottom, coverTop, coverBottom,
                newWindow, cellHeight, picture ?? -1, cause ?? -1
            )
        }
    }

    /// The held frames `action` brings on, each placed by `Coverage`: the pane's geometry is read before `action`,
    /// then on every turn of the run loop that finds a frame held, until `seconds` have passed or `maxSamples` were
    /// taken. With `untilHoldEnds`, sampling also stops once a sampled hold has ended; otherwise the rest of `seconds`
    /// is waited out. Sampling also stops at a later hold's picture (`heldPicture`), which the read from before
    /// `action` doesn't describe. As `sampleHeldCoverage(for:maxSamples:untilHoldEnds:_:)` in the UI tests.
    static func sample(
        for seconds: TimeInterval, maxSamples: Int = 6, untilHoldEnds: Bool = false, _ action: () -> Void
    ) -> [Coverage] {
        let before = RedrawAppProbe.document()
        action()
        var samples: [Coverage] = []
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, samples.count < maxSamples {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            guard RedrawAppProbe.rows()?.isHeld == true else {
                if untilHoldEnds, !samples.isEmpty { break }
                continue
            }
            let during = RedrawAppProbe.document()
            guard (during["heldY"] ?? -1) != -1 else { continue }
            if let first = samples.first?.picture, during["heldPicture"] != first { break }
            samples.append(Coverage(before: before, during: during))
        }
        if !untilHoldEnds { RunLoop.current.run(until: end) }
        return samples
    }

    /// Checks every held frame sampled over `transitions`, as `assertHeldFramesCover(_:mustHold:)` does: each shows
    /// at least 90% of the rows that could show, and covers at least 95% of the pane's window; where `mustHold`, a
    /// transition with no held frame fails too. The numbers are attached to `test` as `held-coverage.txt`.
    static func assertCover(
        _ transitions: [(name: String, samples: [Coverage])],
        mustHold: Bool,
        in test: XCTestCase,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let report = transitions.flatMap { name, samples in
            samples.isEmpty ? ["\(name): no held frame sampled"] : samples.map { "\(name): \($0)" }
        }
        let text = report.joined(separator: "\n")
        print("HeldCoverage:\n\(text)")
        let attachment = XCTAttachment(string: text)
        attachment.name = "held-coverage.txt"
        attachment.lifetime = .keepAlways
        test.add(attachment)
        var failures: [String] = []
        for (name, samples) in transitions {
            if samples.isEmpty, mustHold { failures.append("\(name): no held frame was sampled") }
            if let coverage = samples.map(\.coverage).min(), coverage < 0.9 {
                failures.append("\(name): the held frame showed too few of the pane's rows")
            }
            if let fill = samples.map(\.fill).min(), fill < 0.95 {
                failures.append("\(name): the held frame left the pane's window uncovered")
            }
        }
        XCTAssertTrue(failures.isEmpty, (failures + [text]).joined(separator: "\n"), file: file, line: line)
    }
}
