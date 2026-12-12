#if DEBUG || VOICEMUX_LIVE_UI_TESTING
import Foundation

// The simulated server's pictures: kitty graphics uploads as tmux writes them in `%output`.
extension SimulatedTmuxServer {
    /// A 4 by 4 PNG, which `uploadsPicture` sends.
    static let picturePNG = "iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAEUlEQVR4nGP477AAjhiI4wAAELEd8eb41x8AAAAASUVORK5CYII="

    /// An 8 by 40 PNG, pink at the top to purple at the bottom, which `uploadsTallPicture` sends.
    static let tallPicturePNG = "iVBORw0KGgoAAAANSUhEUgAAAAgAAAAoEAIAAAAcUfCpAAAAaklEQVQ4y82UwQ3AIAwDQeqfTMlwfMpIdI/SsEIPyRH8T7Flm+xea2vp97umec8DAK99ECj4glySeU/Qw62XxIEHeQiRRAGWg7x8AXvAF0LKB3PAHg4sX0BwGzmgTcs9zEN/PgTslE+6hwWq95Fo8F9xcQAAAABJRU5ErkJggg=="

    /// The upload of picture `id`, a virtual placement 12 cells by 3, wrapped for tmux's passthrough and written as
    /// tmux writes `%output`: control characters and backslashes in three-digit octal.
    static func pictureUpload(id: UInt8, tall: Bool = false, interleaved: Bool = false) -> String {
        let png = tall ? tallPicturePNG : picturePNG
        let command = "\u{1b}_Ga=T,U=1,q=2,f=100,i=\(id),c=12,r=3;\(png)\u{1b}\\"
        var wrapped = "\u{1b}Ptmux;" + command.replacingOccurrences(of: "\u{1b}", with: "\u{1b}\u{1b}") + "\u{1b}\\"
        if interleaved, let semicolon = wrapped.firstIndex(of: ";"), let payload = wrapped[semicolon...].dropFirst().firstIndex(of: ";") {
            // Mid-payload: a synchronized frame with a title and a link, each ended by `ESC \`, and some text.
            let frame = "\u{1b}[?2026h\u{1b}[2K\u{1b}[1A\u{1b}]0;* Claude\u{1b}\\\u{1b}]8;;https://example.com/\u{1b}\\docs"
                + "\u{1b}]8;;\u{1b}\\ * thinking\r\n\u{1b}[?2026l"
            let middle = wrapped.index(payload, offsetBy: png.count / 2)
            wrapped.insert(contentsOf: frame, at: middle)
        }
        return controlEscaped(wrapped)
    }

    /// Picture `id`'s upload in two chunks, each its own passthrough as `kitty-img` sends them, escaped for
    /// `%output`: between them the pane is mid-upload. `placed`, it's 12 cells by 3, as `pictureUpload`'s is.
    static func pictureUploadInTwo(id: UInt8, placed: Bool = false) -> (first: String, last: String) {
        let half = picturePNG.count / 8 * 4
        func passthrough(_ command: String) -> String {
            controlEscaped("\u{1b}Ptmux;\u{1b}\u{1b}_G" + command + "\u{1b}\u{1b}\\\u{1b}\\")
        }
        return (
            passthrough("a=T,U=1,q=2,f=100,i=\(id)\(placed ? ",c=12,r=3" : ""),m=1;" + picturePNG.prefix(half)),
            passthrough("m=0;" + picturePNG.dropFirst(half))
        )
    }

    /// Picture `id`'s three rows of twelve placeholders, in its colour, escaped for `%output`.
    static func picturePlaceholderRows(id: UInt8) -> String {
        let row = "\\033[38;5;\(id)m" + String(repeating: "\u{10EEEE}", count: 12) + "\\033[39m\\015\\012"
        return String(repeating: row, count: 3)
    }

    /// `text` as tmux writes a pane's output in `%output`: control bytes and backslashes as octal escapes.
    static func controlEscaped(_ text: String) -> String {
        text.utf8.map { byte in
            byte < 0x20 || byte == UInt8(ascii: "\\")
                ? "\\" + String(repeating: "0", count: 3 - String(byte, radix: 8).count) + String(byte, radix: 8)
                : String(UnicodeScalar(byte))
        }.joined()
    }
}
#endif
