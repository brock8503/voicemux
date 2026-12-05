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
            "v1.2", "e.g.", "and/or", "1/2", "wait...", "user@host", "~/notes.md", "--output=file", "world.",
            "src/", "https://example.com/a.html", "/", "x.y",
        ] {
            XCTAssertNil(candidate(word), word)
        }
    }
}
