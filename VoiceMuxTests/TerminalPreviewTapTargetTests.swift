import XCTest

@testable import VoiceMux

/// The word Ghostty finds under a tap, and whether it opens a preview.
final class TerminalPreviewTapTargetTests: XCTestCase {
    private func candidate(_ word: String) -> TerminalPreviewCandidate? {
        TerminalPreviewTapTarget.candidate(for: word)
    }

    func testPathsOpen() {
        XCTAssertEqual(candidate("README.md")?.path, .relative("README.md"))
        XCTAssertEqual(candidate("/etc/hosts")?.path, .absolute("/etc/hosts"))
        XCTAssertEqual(candidate("./build.sh.")?.path, .relative("./build.sh"))
        XCTAssertEqual(candidate("(docs/setup.md),")?.path, .relative("docs/setup.md"))
        XCTAssertEqual(candidate("VoiceMuxApp/Sources/Preview/MenuPicker.swift")?.path,
                       .relative("VoiceMuxApp/Sources/Preview/MenuPicker.swift"))
        XCTAssertEqual(candidate("docs/README")?.path, .relative("docs/README"))
    }

    /// Ghostty's path pattern runs on over a space into the next run of path characters, which a shell operator
    /// after the path is (`cd ~/Development/scratch &&`): the link is the path alone, and anything after the
    /// operator goes with it.
    func testAShellOperatorAfterAPathIsNotPartOfTheLink() {
        let cut = TerminalPreviewTapTarget.linkTextBeforeShellOperator
        XCTAssertEqual(cut("~/Development/scratch &&"), "~/Development/scratch")
        XCTAssertEqual(cut("~/Development/scratch && printf done"), "~/Development/scratch")
        XCTAssertEqual(cut("/tmp/a.txt ; ls"), "/tmp/a.txt")
        XCTAssertEqual(cut("/tmp/a.txt &"), "/tmp/a.txt")
        XCTAssertEqual(cut("build/out;"), "build/out;", "no space: not Ghostty's space run")
        // A path with spaces in it keeps them.
        XCTAssertEqual(cut("~/My Documents/notes.txt"), "~/My Documents/notes.txt")
        XCTAssertEqual(cut("/tmp/a - copy.txt"), "/tmp/a - copy.txt")
    }

    /// A link Ghostty matches whole keeps a grep or compiler location after the path.
    func testALocationAfterThePathIsDropped() {
        XCTAssertEqual(candidate("docs/setup.md:42:The")?.path, .relative("docs/setup.md"))
        XCTAssertEqual(candidate("Sources/App.swift:12:7:")?.path, .relative("Sources/App.swift"))
    }

    func testLocalAddressesOpen() {
        XCTAssertEqual(candidate("http://localhost:5173/")?.localhostTarget?.port, 5173)
    }

    func testAHyperlinkOpensItsDestination() {
        XCTAssertEqual(
            TerminalPreviewTapTarget.candidate(for: "notes", explicitTarget: "file:///home/me/notes.txt")?.path,
            .absolute("/home/me/notes.txt")
        )
    }

    func testProseDoesNotOpen() {
        for word in [
            "v1.2", "e.g.", "and/or", "1/2", "wait...", "user@host", "~notes.md", "--output=file", "world.",
            "src/", "https://example.com/a.html", "/", "x.y",
        ] {
            XCTAssertNil(candidate(word), word)
        }
    }

    // MARK: Paths a program wrapped

    private typealias Cell = TerminalPreviewTapTarget.Cell

    /// What a tap on `word`, found by Ghostty from `start` to `end`, previews among `rows` 20 columns wide.
    private func wrapped(_ word: String, _ start: (Int, Int), _ end: (Int, Int), _ rows: [String]) -> String? {
        TerminalPreviewTapTarget.candidate(
            for: word,
            from: Cell(row: start.0, column: start.1),
            to: Cell(row: end.0, column: end.1),
            rows: rows,
            columns: 20
        )?.remotePath
    }

    // Ink breaks "see VoiceMuxApp/Sources/Preview/MenuPicker.swift now" at 20 columns, indenting its continuation
    // rows two spaces; Ghostty finds only the row's own part, as no row carries the wrap flag.
    private let inkRows = [
        "see VoiceMuxApp/Sour",
        "  ces/Preview/MenuPi",
        "  cker.swift now",
        "$ ",
    ]

    func testATapOnAnyPartOfAPathAProgramWrappedOpensTheWholePath() {
        let path = "VoiceMuxApp/Sources/Preview/MenuPicker.swift"
        XCTAssertEqual(wrapped("VoiceMuxApp/Sour", (0, 4), (0, 19), inkRows), path, "first part")
        XCTAssertEqual(wrapped("ces/Preview/MenuPi", (1, 2), (1, 19), inkRows), path, "middle part")
        XCTAssertEqual(wrapped("cker.swift", (2, 2), (2, 11), inkRows), path, "last part")
        XCTAssertNil(wrapped(" ", (1, 0), (1, 0), inkRows), "the indent of a row it wrapped onto is not part of it")
    }

    func testAPathWrappedWithNoIndentJoins() {
        let rows = ["cat /var/log/install", ".log && echo done"]
        XCTAssertEqual(wrapped(".log", (1, 0), (1, 3), rows), "/var/log/install.log")
        XCTAssertEqual(wrapped("/var/log/install", (0, 4), (0, 19), rows), "/var/log/install.log")
    }

    /// Ghostty already joined a soft wrap: the word spans the rows, and nothing more is added.
    func testASoftWrappedPathGhosttyJoinedIsKept() {
        let rows = ["open docs/guides/set", "up.md please"]
        XCTAssertEqual(wrapped("docs/guides/setup.md", (0, 5), (1, 4), rows), "docs/guides/setup.md")
    }

    /// Text that only happens to meet the edge stays the word alone when the joined text isn't a path.
    func testRowsThatDoNotFormAPathFallBackToTheWord() {
        let rows = ["build: src/main.swif", "t", "ok"]
        XCTAssertEqual(wrapped("src/main.swif", (0, 7), (0, 19), rows), "src/main.swift")
        let prose = ["see README.md versio", "n two of it"]
        XCTAssertEqual(wrapped("README.md", (0, 4), (0, 12), prose), "README.md", "doesn't reach the edge")
        let words = ["a path: notes/today", "and more"]
        XCTAssertEqual(
            TerminalPreviewTapTarget.hardWrappedWord(
                "notes/today", from: Cell(row: 0, column: 8), to: Cell(row: 0, column: 18), rows: words, columns: 20
            ),
            nil,
            "ends a column short of the edge"
        )
        let unrelated = ["ls: 1.2.3.4.5.6.7.8", "9.10 v2"]
        XCTAssertNil(wrapped("1.2.3.4.5.6.7.8", (0, 4), (0, 18), unrelated))
    }

    /// The cells a selection names can be a row off the screen's text while scrolled; the word's own row is used.
    func testASelectionARowOffFindsTheWordsRow() {
        let path = "VoiceMuxApp/Sources/Preview/MenuPicker.swift"
        XCTAssertEqual(wrapped("ces/Preview/MenuPi", (0, 2), (0, 19), inkRows), path, "named a row above")
        XCTAssertEqual(wrapped("ces/Preview/MenuPi", (2, 2), (2, 19), inkRows), path, "named a row below")
        XCTAssertEqual(wrapped("nowhere/on/screen", (1, 2), (1, 18), inkRows), "nowhere/on/screen")
    }

    func testWideCharactersBeforeAWrappedPathKeepTheColumns() {
        // "日本" takes cells 0 to 3, so the path's first part ends in the last column, 19.
        let rows = ["日本 docs/a/b/c/d/e", "/f.md"]
        XCTAssertEqual(wrapped("docs/a/b/c/d/e", (0, 5), (0, 19), rows), "docs/a/b/c/d/e/f.md")
    }

    // MARK: A shell command wrapped at a phone's width

    /// The command of cut 15, as bash echoed it in a 37-column pane and a capture printed it back: a row each, cut at
    /// the pane's edge. The view draws 8 rows of history above them, under the top bars, so a selection's cells
    /// count those first.
    private static let commandRows = [
        "bash-5.3$ clear; for f in 1-trust-bou",
        "ndaries 2-ssh-connect 3-voice-agent; ",
        "do echo $f; kitty-img -w 36 -H 12 /Us",
        "ers/kylemcfarland/Development/scratch",
        "/voicemux-security/$f-600.png; done",
        "1-trust-boundaries",
    ]
    private static let overscan = 8

    /// What a tap on `word`, in grid row `row` from `columns`, opens among `rows` 37 columns wide.
    private func tap(_ word: String, row: Int, _ columns: ClosedRange<Int>, rows: [String] = commandRows) -> TerminalTapTarget? {
        TerminalTapTarget.resolve(
            word: word,
            from: Cell(row: row + Self.overscan, column: columns.lowerBound),
            to: Cell(row: row + Self.overscan, column: columns.upperBound),
            rows: TerminalTapTarget.viewRows(rows, topOverscanRows: Self.overscan),
            columns: 37
        )
    }

    /// No part of a path with a shell variable in it opens: not the cut-off `/Us`, not the middle row on its own
    /// in the pane's folder, not the `$f-600.png` it ends in.
    func testNoPartOfTheCommandsVariablePathOpens() {
        XCTAssertNil(tap("/Us", row: 2, 34...36), "the first part")
        XCTAssertNil(tap("ers/kylemcfarland/Development/scratch", row: 3, 0...36), "the middle row")
        XCTAssertNil(tap("/voicemux-security/$f-600.png;", row: 4, 0...29), "the last part")
        XCTAssertNil(tap("f-600.png", row: 4, 20...28), "the name after the variable")
    }

    /// The same command naming one file opens all of it from any of its rows, with nothing added or dropped at the
    /// cuts, and the highlight on its own cells, below the history drawn above the grid.
    func testEachRowOfTheCommandsPathOpensTheWholePath() {
        let rows = Self.commandRows.map { $0.replacingOccurrences(of: "$f-600.png", with: "a-600.png ") }
        let path = "/Users/kylemcfarland/Development/scratch/voicemux-security/a-600.png"
        XCTAssertEqual(tap("/Us", row: 2, 34...36, rows: rows)?.previewCandidate?.remotePath, path)
        XCTAssertEqual(
            tap("ers/kylemcfarland/Development/scratch", row: 3, 0...36, rows: rows)?.previewCandidate?.remotePath, path
        )
        let last = tap("/voicemux-security/a-600.png", row: 4, 0...27, rows: rows)
        XCTAssertEqual(last?.previewCandidate?.remotePath, path)
        XCTAssertEqual(last?.segments, [
            TerminalTapTarget.Segment(row: 2 + Self.overscan, columns: 34...36),
            TerminalTapTarget.Segment(row: 3 + Self.overscan, columns: 0...36),
            TerminalTapTarget.Segment(row: 4 + Self.overscan, columns: 0...27),
        ])
    }

    /// Rows that aren't the same wrapped line are never mixed in: a path that ends short of the edge stays itself.
    func testAPathEndingShortOfTheEdgeJoinsNothing() {
        let rows = ["cat /etc/hosts", "ers/kylemcfarland/Development/scratch"]
        XCTAssertEqual(tap("/etc/hosts", row: 0, 4...13, rows: rows)?.previewCandidate?.remotePath, "/etc/hosts")
    }

    func testShellSyntaxIsNotAPath() {
        for word in ["/tmp/$f-600.png", "src/*.swift", "${HOME}/notes.md", "docs/file?.md", "a/[ab].txt", "`pwd`/x.md"] {
            XCTAssertNil(candidate(word), word)
        }
        XCTAssertEqual(candidate("docs/setup.md?")?.path, .relative("docs/setup.md"), "a question ending a sentence")
    }

    // MARK: A command run in the background

    /// What a tap on the word at `columns` of `line` opens, the word being the run of non-blank characters there,
    /// as Ghostty finds it.
    private func tapInLine(_ line: String, _ columns: ClosedRange<Int>) -> String? {
        let characters = Array(line)
        let word = String(characters[columns])
        return TerminalTapTarget.resolve(
            word: word,
            from: Cell(row: 0, column: columns.lowerBound),
            to: Cell(row: 0, column: columns.upperBound),
            rows: [line],
            columns: 60
        )?.candidate.selectionText
    }

    /// The columns of `word`, the `occurrence`th time it is in `line`.
    private func columns(of word: String, in line: String, occurrence: Int = 1) -> ClosedRange<Int> {
        var from = line.startIndex
        var range = line.range(of: word)!
        for _ in 1..<occurrence {
            from = range.upperBound
            range = line.range(of: word, range: from..<line.endIndex)!
        }
        let start = line.distance(from: line.startIndex, to: range.lowerBound)
        return start...(start + word.count - 1)
    }

    /// A path or address before a background `&` or an `&&` opens without them, a space between or not.
    func testAPathBeforeAnAmpersandOpensWithoutIt() {
        let cases: [(line: String, word: String, occurrence: Int, opens: String)] = [
            ("./build.sh &", "./build.sh", 1, "./build.sh"),
            ("~/x/app.log &", "~/x/app.log", 1, "~/x/app.log"),
            ("tail -f /tmp/app.log &", "/tmp/app.log", 1, "/tmp/app.log"),
            ("./build.sh & ./main.swift &", "./build.sh", 1, "./build.sh"),
            ("./build.sh & ./main.swift &", "./main.swift", 1, "./main.swift"),
            ("/tmp/report.txt && echo ok", "/tmp/report.txt", 1, "/tmp/report.txt"),
            ("./build.sh&", "./build.sh&", 1, "./build.sh"),
            ("/tmp/report.txt&& echo ok", "/tmp/report.txt&&", 1, "/tmp/report.txt"),
            ("http://localhost:8765/ &", "http://localhost:8765/", 1, "http://localhost:8765/"),
        ]
        for item in cases {
            let span = columns(of: item.word, in: item.line, occurrence: item.occurrence)
            XCTAssertEqual(tapInLine(item.line, span), item.opens, "\(item.line): a tap on \(item.word)")
            XCTAssertEqual(candidate(item.word)?.selectionText, item.opens, "\(item.word) alone")
        }
    }

    /// An address keeps an `&` inside its query.
    func testAnAddressKeepsAnAmpersandInItsQuery() {
        let line = "open http://localhost:8765/?a=1&b=2 &"
        XCTAssertEqual(
            tapInLine(line, columns(of: "http://localhost:8765/?a=1&b=2", in: line)),
            "http://localhost:8765/?a=1&b=2"
        )
    }

    // MARK: A sentence a program wrapped

    /// Claude Code's answer in the user's photo, as Ink wrapped it at 37 columns with its two-column indent: the row
    /// ending "directory." and the row starting "I'm" are two sentences, not a path cut in two.
    private static let proseRows = [
        "● The per-byte append was quadratic",
        "  on large images, and the cache",
        "  index can double-count a file",
        "  through a symlinked temp directory.",
        "  I'm fixing both before the build.",
    ]

    func testASentencesEndAndTheNextsStartAreNotJoinedIntoAPath() {
        XCTAssertEqual(Self.proseRows[3].count, 37, "the row ends in the last column")
        let rows = Self.proseRows
        func tapRow(_ word: String, row: Int) -> TerminalTapTarget? {
            let start = rows[row].distance(from: rows[row].startIndex, to: rows[row].range(of: word)!.lowerBound)
            return TerminalTapTarget.resolve(
                word: word,
                from: Cell(row: row, column: start),
                to: Cell(row: row, column: start + word.count - 1),
                rows: rows,
                columns: 37
            )
        }
        XCTAssertNil(tapRow("directory.", row: 3), "a tap on directory.")
        XCTAssertNil(tapRow("I", row: 4), "a tap on I")
        XCTAssertNil(tapRow("I'm", row: 4), "a tap on I'm")
        XCTAssertNil(
            TerminalPreviewTapTarget.hardWrappedWord(
                "directory.", from: Cell(row: 3, column: 27), to: Cell(row: 3, column: 36), rows: rows, columns: 37
            ),
            "nothing joins"
        )
        // Soft-wrapped, Ghostty finds the word across the rows itself.
        let soft = ["through a symlinked temp directory.", "I'm fixing both before the build."]
        XCTAssertNil(TerminalTapTarget.resolve(
            word: "directory.I", from: Cell(row: 0, column: 25), to: Cell(row: 1, column: 0), rows: soft, columns: 35
        ), "a soft wrap of the same sentences")
        let softThe = ["see the temp directory.", "The cache is fine."]
        XCTAssertNil(TerminalTapTarget.resolve(
            word: "directory.The", from: Cell(row: 0, column: 13), to: Cell(row: 1, column: 2), rows: softThe, columns: 23
        ), "a capital word after the break")
    }

    /// A path a program wrapped after a dot still joins when the next row goes on in lower case or a symbol, as
    /// paths do.
    func testAPathWrappedAfterADotStillJoins() {
        let rows = ["open docs/guide/readme.", "  md now"]
        XCTAssertEqual(wrappedAt(23, "docs/guide/readme.", (0, 5), (0, 22), rows), "docs/guide/readme.md")
        let soft = ["open docs/guide/readme.", "md now"]
        XCTAssertEqual(
            TerminalTapTarget.resolve(
                word: "docs/guide/readme.md", from: Cell(row: 0, column: 5), to: Cell(row: 1, column: 1),
                rows: soft, columns: 23
            )?.candidate.selectionText,
            "docs/guide/readme.md"
        )
    }

    /// A one-letter extension is a file's when it is lower case or a capital one in use; otherwise it is prose.
    func testAOneLetterExtensionIsLowerCaseOrKnown() {
        for word in ["main.c", "util.h", "analysis.R", "boot.S", "view.m"] {
            XCTAssertNotNil(candidate(word), word)
        }
        for word in ["directory.I", "e.g", "end.A", "Hello.I"] {
            XCTAssertNil(candidate(word), word)
        }
    }

    private func wrappedAt(
        _ columns: Int, _ word: String, _ start: (Int, Int), _ end: (Int, Int), _ rows: [String]
    ) -> String? {
        TerminalPreviewTapTarget.candidate(
            for: word,
            from: Cell(row: start.0, column: start.1),
            to: Cell(row: end.0, column: end.1),
            rows: rows,
            columns: columns
        )?.remotePath
    }
}
