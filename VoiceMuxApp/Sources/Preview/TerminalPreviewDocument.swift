import Foundation
import ImageIO

/// How the preview sheet shows a downloaded file: its text as it is, or its picture. Anything else goes to Quick
/// Look, as before.
enum TerminalPreviewFileContent: Equatable, Sendable {
    case text(TerminalPreviewText)
    case image
    case quickLook

    /// The picture formats WebKit draws, by extension: an `<img>` runs none of an SVG's scripts.
    static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "svg", "bmp", "tif", "tiff", "ico",
    ]

    /// The most text the sheet shows: past it, the start of the file, cut at a line break.
    static let textDisplayLimit = 1024 * 1024

    /// Reads at most `textLimit` bytes of the file: a picture by its extension, text when what was read is UTF-8
    /// without control characters other than tab, line breaks, form feed and escape.
    static func classify(_ url: URL, textLimit: Int = textDisplayLimit) throws -> Self {
        let fileExtension = url.pathExtension.lowercased()
        if imageExtensions.contains(fileExtension) {
            // A page with no scripts can't tell a picture that failed to decode, so it's checked here; SVG is text
            // that WebKit draws.
            if fileExtension == "svg" { return .image }
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  CGImageSourceGetCount(source) > 0,
                  CGImageSourceGetStatus(source) == .statusComplete
            else { return .quickLook }
            return .image
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer {
            do {
                try handle.close()
            } catch {
                VoiceMuxLog.closeFailed(.terminal, "preview.classifyCloseFailed", error: error)
            }
        }
        var data = try handle.read(upToCount: textLimit + 1) ?? Data()
        let isTruncated = data.count > textLimit
        if isTruncated {
            data = data.prefix(textLimit)
            // Cut at the last line break, so no character is split and no line shows half.
            if let lastBreak = data.lastIndex(of: 0x0A) {
                data = data.prefix(through: lastBreak)
            }
        }
        var probe = TerminalPreviewTextProbe()
        probe.consume(data)
        guard probe.isText, let text = String(data: data, encoding: .utf8) else { return .quickLook }
        return .text(TerminalPreviewText(text: text, isTruncated: isTruncated))
    }
}

struct TerminalPreviewText: Equatable, Sendable {
    let text: String
    /// Only the start of the file is in `text`.
    let isTruncated: Bool
}

/// Whether bytes read as text: valid UTF-8 with no control characters but tab, line feed, carriage return, form
/// feed and escape (logs keep their colour codes).
struct TerminalPreviewTextProbe: Sendable {
    private var continuationByteCount = 0
    private var nextContinuationRange: ClosedRange<UInt8> = 0x80...0xBF
    private var valid = true

    var isText: Bool { valid && continuationByteCount == 0 }

    mutating func consume(_ data: Data) {
        guard valid else { return }
        for byte in data {
            if continuationByteCount > 0 {
                guard nextContinuationRange.contains(byte) else {
                    valid = false
                    return
                }
                continuationByteCount -= 1
                nextContinuationRange = 0x80...0xBF
                continue
            }
            switch byte {
            case 0x09, 0x0A, 0x0C, 0x0D, 0x1B: continue
            case 0x00...0x1F, 0x7F:
                valid = false
                return
            case 0x20...0x7E: continue
            case 0xC2...0xDF: begin(1)
            case 0xE0: begin(2, first: 0xA0...0xBF)
            case 0xE1...0xEC, 0xEE...0xEF: begin(2)
            case 0xED: begin(2, first: 0x80...0x9F)
            case 0xF0: begin(3, first: 0x90...0xBF)
            case 0xF1...0xF3: begin(3)
            case 0xF4: begin(3, first: 0x80...0x8F)
            default:
                valid = false
                return
            }
        }
    }

    private mutating func begin(_ count: Int, first: ClosedRange<UInt8> = 0x80...0xBF) {
        continuationByteCount = count
        nextContinuationRange = first
    }
}

/// The pages the preview's web view shows, in the terminal's colours and font. They run no scripts.
enum TerminalPreviewPage {
    struct Style: Equatable {
        let backgroundHex: UInt32
        let foregroundHex: UInt32
        /// The line numbers' colour: the theme's secondary text, light enough to read.
        let dimHex: UInt32
        let fontSize: Double

        init(theme: TerminalTheme, fontSize: Double) {
            backgroundHex = theme.drawerSurfaceHex
            foregroundHex = theme.terminalForegroundHex
            dimHex = Self.secondaryHex(foreground: foregroundHex, background: backgroundHex)
            self.fontSize = fontSize
        }

        static func secondaryHex(foreground: UInt32, background: UInt32) -> UInt32 {
            func color(_ hex: UInt32) -> GhosttyTerminalColors.Color {
                .init(red: UInt8((hex >> 16) & 0xFF), green: UInt8((hex >> 8) & 0xFF), blue: UInt8(hex & 0xFF))
            }
            let secondary = GhosttyTerminalColors(foreground: color(foreground), background: color(background), palette: [])
                .secondaryText
            return UInt32(secondary.red) << 16 | UInt32(secondary.green) << 8 | UInt32(secondary.blue)
        }
    }

    static let fontFamily = "VoiceMuxTerminal"
    /// Ghostty's built-in font size off macOS, which an iPad terminal with no size set keeps.
    static let ghosttyDefaultFontSize: Double = 12

    /// The terminal's own text size for its server's effective settings, by the rule the terminal on screen
    /// uses: the size set, else the device's (a phone's follows Dynamic Type).
    @MainActor
    static func fontSize(for settings: TerminalSettings) -> Double {
        fontSize(terminalFontSize: GhosttyTerminalAppearancePolicy.currentDeviceFontSize(settings: settings))
    }

    /// `terminalFontSize` is nil only where Ghostty keeps its built-in size.
    static func fontSize(terminalFontSize: Float32?) -> Double {
        terminalFontSize.map(Double.init) ?? ghosttyDefaultFontSize
    }

    /// The terminal's face, embedded so the page needs no file access for it. Read once.
    static let fontFace: String = {
        guard let url = Bundle.main.url(forResource: "JetBrainsMono-Regular", withExtension: "ttf"),
              let data = try? Data(contentsOf: url)
        else { return "" }
        return "@font-face { font-family: '\(fontFamily)'; src: url(data:font/ttf;base64,\(data.base64EncodedString())); }"
    }()

    static func escaped(_ text: some StringProtocol) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        for character in text {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default: out.append(character)
            }
        }
        return out
    }

    private static func css(_ hex: UInt32) -> String { String(format: "#%06x", hex & 0xFFFFFF) }

    private static func head(_ style: Style, extraCSS: String, scalable: Bool) -> String {
        let viewport = scalable
            ? "width=device-width, initial-scale=1, minimum-scale=1, maximum-scale=8"
            : "width=device-width, initial-scale=1"
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="viewport" content="\(viewport)">
        <style>
        \(fontFace)
        html, body { margin: 0; background: \(css(style.backgroundHex)); color: \(css(style.foregroundHex)); }
        body { font: \(style.fontSize)px/1.5 '\(fontFamily)', ui-monospace, monospace; -webkit-text-size-adjust: none; font-variant-ligatures: none; }
        \(extraCSS)
        </style></head>
        """
    }

    /// The file's text as it is, a number before each line, wrapped to the sheet's width.
    static func text(_ text: TerminalPreviewText, style: Style) -> String {
        // "\r\n" is one Character, so both breaks are matched.
        var lines = text.text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
        // A final line break ends the last line; it doesn't start an empty one.
        if lines.count > 1, lines.last?.isEmpty == true { lines.removeLast() }
        var body = ""
        body.reserveCapacity(text.text.utf8.count + lines.count * 48)
        for (index, line) in lines.enumerated() {
            let content = line.hasSuffix("\r") ? line.dropLast() : line[...]
            let indent = hangingIndent(of: content)
            let hang = indent > 0 ? " style=\"--h:\(indent)ch\"" : ""
            body += "<div class=l><span class=n>\(index + 1)</span><span class=t\(hang)>\(escaped(content))</span></div>"
        }
        if text.isTruncated {
            body += "<p class=cut>The file goes on: the preview shows its first \(lines.count) lines.</p>"
        }
        let numberWidth = String(lines.count).count
        let css = """
        body { padding: 8px 0 40px; }
        .l { display: flex; }
        .n { flex: none; min-width: \(numberWidth)ch; padding: 0 10px 0 8px; text-align: right; color: \(Self.css(style.dimHex)); -webkit-user-select: none; user-select: none; }
        .t { white-space: pre-wrap; word-break: break-word; overflow-wrap: anywhere; padding-right: 12px; min-width: 0; tab-size: \(tabWidth); padding-left: calc(var(--h, 0ch) + \(hangingExtra)ch); text-indent: calc(-1 * (var(--h, 0ch) + \(hangingExtra)ch)); }
        .cut { margin: 16px 12px; color: \(Self.css(style.dimHex)); }
        """
        return head(style, extraCSS: css, scalable: false) + "<body>\(body)</body></html>"
    }

    static let tabWidth = 4
    /// How much further than its own indent a wrapped line's continuation starts, so it reads as one line.
    static let hangingExtra = 2

    /// The columns a line's leading spaces and tabs take: its wrapped rows start that far in (plus
    /// `hangingExtra`), under its text, not back at the gutter.
    static func hangingIndent(of line: Substring) -> Int {
        var columns = 0
        for character in line {
            if character == " " {
                columns += 1
            } else if character == "\t" {
                columns += tabWidth - columns % tabWidth
            } else {
                break
            }
        }
        return columns
    }

    /// A picture fitted to the sheet's width on the terminal's background; pinch to zoom.
    static func image(fileName: String, style: Style) -> String {
        let source = fileName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileName
        let css = """
        body { display: flex; align-items: flex-start; justify-content: center; min-height: 100vh; }
        img { display: block; max-width: 100%; height: auto; }
        """
        return head(style, extraCSS: css, scalable: true)
            + "<body><img src=\"\(escaped(source))\" alt=\"\(escaped(fileName))\"></body></html>"
    }
}
