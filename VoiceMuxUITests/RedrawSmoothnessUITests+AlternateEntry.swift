import XCTest

// A full-screen program's entry: its first frames, before tmux gives it the rows above the toolbar.
extension RedrawSmoothnessUITests {
    /// A full-screen program draws its first frame at the rows the shell had, the tall grid's, until tmux gives it the
    /// rows above the toolbar's keys (`TmuxClientSizePolicy.altRows`); it then draws again at those. From that first
    /// frame the pane shows only those rows, so the rest never shows running on under the toolbar before it goes.
    /// A slow link keeps the first frame up for seconds. In a screenshot of it, the band between the program's last
    /// row and the toolbar's keys is empty. The rows are placed from the first frame's own geometry: its last drawn
    /// row is the tall grid's last.
    @MainActor
    func testAFullScreenProgramsFirstFrameShowsOnlyItsRows() throws {
        app.launchEnvironment["VOICEMUX_TALL_SCREEN"] = "1"
        // The reads from the first frame to its mark (rows, screenshot, document, events) can take over 1.5 s on a
        // loaded simulator, so the link is slow enough that the program's rows come well after them.
        app.launchEnvironment["VOICEMUX_UI_TEST_TMUX_NETWORK"] = "seed=1,latency=3000-3000"
        launch(redraw: "alternate_after=12", scrollback: 100)
        let mark = try eventMark()
        let deadline = Date().addingTimeInterval(30)
        var rows = try readRows()
        while Date() < deadline, !(rows.rows.first ?? "").contains("alternate") {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            rows = try readRows()
        }
        let first = app.screenshot().image
        let document = try readDocument()
        let shotMark = try eventMark()
        XCTAssertTrue(
            (rows.rows.first ?? "").contains("alternate row 1"), "the pane never went to its alternate screen: \(rows)"
        )

        let entered = try waitForEvent("clientSize.policy", since: mark, where: { $0["alt"] == "1" }, timeout: 15)
        let altRows = try XCTUnwrap(entered["alt_rows"].flatMap(Int.init), "the policy has no alternate rows")
        let shown = try XCTUnwrap(entered["visible_rows"].flatMap(Double.init), "the policy has no shown rows")
        let factor = try XCTUnwrap(entered["factor"].flatMap(Double.init), "the policy has no factor")
        let tallRows = Int((factor * shown - 1e-9).rounded(.up))
        XCTAssertGreaterThan(tallRows, altRows, "the tall grid isn't taller than the program's rows")
        let resized = try waitForEvent(
            "pane.resized", since: mark, where: { $0["tmux_cells"]?.hasSuffix("x\(altRows)") == true }, timeout: 15
        )
        XCTAssertGreaterThan(resized.number, shotMark, "the first frame was read after the program's rows came")

        // The first frame's last drawn row is its tall grid's last; the program's own end `tallRows - altRows` above.
        let cell = try XCTUnwrap(document["cellHeight"], "the pane document probe has no row height")
        let paneTop = (document["screenY"] ?? 0) + (document["surfaceY"] ?? 0) - (document["offsetY"] ?? 0)
        let lastRowBottom = paneTop + (document["contentBottom"] ?? 0) - Double(tallRows - altRows) * cell
        let key = app.buttons["terminal.toolbar-key.0"]
        XCTAssertTrue(key.waitForExistence(timeout: 5), "no toolbar key")
        // The left half, down to the toolbar's keys, or the agent's bar if it reaches in there.
        var band = CGRect(
            x: 8, y: lastRowBottom + 2, width: first.size.width / 2, height: key.frame.minY - lastRowBottom - 4
        )
        let dock = app.descendants(matching: .any)["agent.dock"].firstMatch
        if dock.exists, dock.frame.intersects(band) { band.size.height = dock.frame.minY - 2 - band.minY }
        XCTAssertGreaterThan(band.height, 8, "no room between the program's last row and the cover: \(document)")

        let pixels = try XCTUnwrap(ScreenshotPixels(first, region: band), "the first frame's band can't be read")
        let attachment = XCTAttachment(image: pixels.image)
        attachment.name = "first-frame-band"
        attachment.lifetime = XCTAttachment.Lifetime.keepAlways
        add(attachment)
        let share = pixels.contentShare()
        print("alternateEntry: altRows=\(altRows) tallRows=\(tallRows) band=\(band) share=\(share) \(document)")
        XCTAssertLessThan(share, 0.01, "the first frame shows rows below the program's own, under the toolbar")
    }
}
