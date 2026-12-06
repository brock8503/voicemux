import XCTest

@testable import VoiceMux

/// A tap on a path printed with shell quoting opens the path the shell would read, spaces and all. The lines are those
/// of `show-paths.sh`'s "spaces and quotes" section, whose files exist on the user's server.
final class TerminalShellWordTapTests: XCTestCase {
    private typealias Cell = TerminalPreviewTapTarget.Cell

    private static let folder = "~/Development/scratch/voicemux-paths"
    private static let reportWithSpaces = folder + "/with space/a report.txt"
    private static let bobsNotes = folder + "/Bob's notes.txt"

    /// The section's lines, each with the path it names.
    private static let lines: [(line: String, opens: String)] = [
        ("'\(folder)/with space/a report.txt'", reportWithSpaces),
        ("\(folder)/with\\ space/a\\ report.txt", reportWithSpaces),
        ("\"\(folder)/Bob's notes.txt\"", bobsNotes),
    ]

    /// How the line reaches the screen: on one row; soft-wrapped at the width, where Ghostty finds a word across the
    /// rows; or cut at the width as a recapture prints a line back, where Ghostty finds each row's part alone.
    private enum Layout: CaseIterable { case oneRow, softWrapped, cutAtTheEdge }

    /// What a tap on each word Ghostty finds in `line` opens, laid out `columns` wide.
    private func taps(_ line: String, columns: Int, layout: Layout) -> [(word: String, opens: String?)] {
        let width = layout == .oneRow ? max(columns, line.count + 1) : columns
        let characters = Array(line)
        let rows = stride(from: 0, to: characters.count, by: width).map {
            String(characters[$0..<min($0 + width, characters.count)])
        }
        func cell(_ offset: Int) -> Cell { Cell(row: offset / width, column: offset % width) }
        // Ghostty's words: runs of non-blank characters, over the rows when they're soft-wrapped, else each row's own.
        var spans: [Range<Int>] = []
        var index = 0
        while index < characters.count {
            if characters[index] == " " { index += 1; continue }
            var end = index
            while end < characters.count, characters[end] != " " {
                end += 1
                if layout == .cutAtTheEdge, end % width == 0 { break }
            }
            spans.append(index..<end)
            index = end
        }
        return spans.map { span in
            let word = String(characters[span])
            let target = TerminalTapTarget.resolve(
                word: word,
                from: cell(span.lowerBound),
                to: cell(span.upperBound - 1),
                rows: rows,
                columns: width
            )
            return (word, target?.candidate.selectionText)
        }
    }

    func testEveryWordOfAQuotedOrEscapedPathOpensThePath() {
        for (line, path) in Self.lines {
            for layout in Layout.allCases {
                for (word, opens) in taps(line, columns: 37, layout: layout) {
                    XCTAssertEqual(opens, path, "\(layout), a tap on \(word) of \(line)")
                }
            }
        }
    }

    /// The highlight is on the printed word, quotes and all, over its rows.
    func testTheHighlightCoversThePrintedWord() throws {
        let line = "cat '\(Self.folder)/with space/a report.txt' now"
        let characters = Array(line)
        let target = try XCTUnwrap(TerminalTapTarget.resolve(
            word: "space/a",
            from: Cell(row: 0, column: line.distance(from: line.startIndex, to: line.range(of: "space/a")!.lowerBound)),
            to: Cell(row: 0, column: line.distance(from: line.startIndex, to: line.range(of: "space/a")!.upperBound) - 1),
            rows: [line],
            columns: characters.count + 1
        ))
        XCTAssertEqual(target.candidate.selectionText, Self.reportWithSpaces)
        XCTAssertEqual(target.span?.start, Cell(row: 0, column: 4))
        XCTAssertEqual(target.span?.end, Cell(row: 0, column: line.count - 5))
    }

    /// What the attachment insertion writes for a file opens the file again.
    func testTheAttachmentInsertionsQuotingRoundTrips() {
        for path in [
            "~/.cache/voicemux/attachments/Bob's report.txt",
            "~/.cache/voicemux/attachments/a b/c d.png",
            "/srv/shared files/it's \"quoted\".md",
        ] {
            let printed = GhosttyAttachmentTerminalInsertionFormatter.insertionText(for: result(path))
            XCTAssertNotEqual(printed, path, "the formatter quotes \(path)")
            for layout in Layout.allCases {
                for (word, opens) in taps("open \(printed)", columns: 37, layout: layout) where word != "open" {
                    XCTAssertEqual(opens, path, "\(layout), a tap on \(word) of \(printed)")
                }
            }
        }
    }

    /// Quoting doesn't make shell syntax a path: a variable or a glob still names no one file.
    func testShellSyntaxInsideQuotesStillDoesNotOpen() {
        for line in ["\"~/x/$f notes.txt\"", "'~/x/*.txt'", "~/x/a\\ $f.txt", "\"~/x/`pwd` b.txt\""] {
            for (word, opens) in taps(line, columns: 80, layout: .oneRow) {
                XCTAssertNil(opens, "a tap on \(word) of \(line)")
            }
        }
    }

    /// A quote that never closes leaves the line to the plain logic, as before.
    func testAnUnmatchedQuoteFallsBackToTheWord() {
        let opened = taps("'~/x/notes.txt and more", columns: 80, layout: .oneRow)
        XCTAssertEqual(opened.first?.opens, "~/x/notes.txt")
        XCTAssertEqual(taps("see ~/x/notes.txt\"", columns: 80, layout: .oneRow)[1].opens, "~/x/notes.txt")
    }

    /// An apostrophe in prose earlier on the line doesn't swallow a quoted path after it.
    func testAnApostropheInProseBeforeAQuotedPathIsSkipped() {
        let line = "it's at '~/x/a report.txt' now"
        let opens = taps(line, columns: 80, layout: .oneRow)
        XCTAssertEqual(opens.first { $0.word == "report.txt'" }?.opens, "~/x/a report.txt")
        XCTAssertEqual(opens.first { $0.word == "'~/x/a" }?.opens, "~/x/a report.txt")
    }

    /// Paths with no quoting keep the plain logic: what it trims and where it stops.
    func testUnquotedPathsAreUnchanged() {
        let opens = taps("./build.sh & ./main.swift:2:7 (docs/setup.md),", columns: 80, layout: .oneRow)
        XCTAssertEqual(opens.map(\.opens), ["./build.sh", nil, "./main.swift", "docs/setup.md"])
    }

    private func result(_ terminalPath: String) -> GhosttyAttachmentTransferResult {
        let sourceID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        return GhosttyAttachmentTransferResult(
            transferID: UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!,
            items: [.remoteFile(sourceID: sourceID, path: GhosttyRemoteAttachmentPath(
                sourceID: sourceID,
                filename: URL(fileURLWithPath: terminalPath).lastPathComponent,
                remoteDirectory: ".cache/voicemux/attachments/workspace/transfer",
                remoteTemporaryPath: ".cache/voicemux/attachments/workspace/transfer/.attachment.part",
                remoteFinalPath: ".cache/voicemux/attachments/workspace/transfer/attachment",
                terminalPath: terminalPath
            ))]
        )
    }
}
