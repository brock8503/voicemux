#if DEBUG || VOICEMUX_LIVE_UI_TESTING
/// Row marks: a test program starts each row with `cells` cells of pure background colours that spell the row's number
/// and which repaint drew it, so a probe reading the pixels on screen (`GhosttyPresentedRowsProbe`) can tell which row
/// each band of the picture is, and from which repaint. Each cell is one of six digits, a colour with every channel
/// full or empty, never black or white, so the terminal's background, text and blends of two marks read as no digit.
enum GhosttyRowMarks {
    /// A colour with each channel full or empty.
    struct Colour: Equatable, Sendable {
        var red: Bool
        var green: Bool
        var blue: Bool
    }

    /// A pixel as the screen shows it.
    struct Pixel: Equatable, Sendable {
        var red: UInt8
        var green: UInt8
        var blue: UInt8

        init(_ red: UInt8, _ green: UInt8, _ blue: UInt8) {
            self.red = red
            self.green = green
            self.blue = blue
        }
    }

    /// The digits' colours.
    static let colours: [Colour] = [
        Colour(red: true, green: false, blue: false), Colour(red: false, green: true, blue: false),
        Colour(red: false, green: false, blue: true), Colour(red: true, green: true, blue: false),
        Colour(red: true, green: false, blue: true), Colour(red: false, green: true, blue: true)
    ]
    /// Cells a mark takes, a digit each. Two cells side by side never share a digit, so each reads as its own run.
    static let cells = 3
    /// Codes three such digits spell: 6 for the first, then 5 for each after.
    static let codes = 150
    /// Repaints a mark tells apart: one more than this ago reads as this many.
    static let repaints = 3
    /// Rows a mark tells apart, the codes over `repaints`: row 50 reads as row 0.
    static let rows = codes / repaints

    /// The code a mark spells for `row` drawn by the `repaint`th repaint.
    static func code(row: Int, repaint: Int) -> Int {
        (row % rows) * repaints + repaint % repaints
    }

    static func row(of code: Int) -> Int { code / repaints }
    static func repaint(of code: Int) -> Int { code % repaints }

    /// The row whose mark follows `row`'s, a row down.
    static func next(after row: Int) -> Int { (row + 1) % rows }

    /// The digits of `code`, first cell first, none the same as the one before it.
    static func digits(of code: Int) -> [Int] {
        let first = code / 25 % 6
        let secondIndex = code / 5 % 5
        let second = secondIndex >= first ? secondIndex + 1 : secondIndex
        let thirdIndex = code % 5
        let third = thirdIndex >= second ? thirdIndex + 1 : thirdIndex
        return [first, second, third]
    }

    /// The code `digits` spell, or nil when they aren't a mark's: the wrong count, or a digit the same as the one
    /// before it.
    static func code(digits: [Int]) -> Int? {
        guard digits.count == cells, digits.allSatisfy({ (0..<6).contains($0) }),
              digits[1] != digits[0], digits[2] != digits[1] else { return nil }
        let second = digits[1] > digits[0] ? digits[1] - 1 : digits[1]
        let third = digits[2] > digits[1] ? digits[2] - 1 : digits[2]
        return digits[0] * 25 + second * 5 + third
    }

    /// The mark for `row` as a program writes it into tmux's `%output`: each cell a space on its digit's colour, then
    /// the colours reset.
    static func escape(row: Int, repaint: Int) -> String {
        digits(of: code(row: row, repaint: repaint)).map { digit in
            let colour = colours[digit]
            let channels = [colour.red, colour.green, colour.blue].map { $0 ? "255" : "0" }.joined(separator: ";")
            return "\\033[48;2;\(channels)m "
        }.joined() + "\\033[0m"
    }

    /// The digit a pixel shows: every channel clearly full or clearly empty, and not black or white. Nil for anything
    /// else: the terminal's background, text, and a mix of two colours.
    static func digit(_ pixel: Pixel) -> Int? {
        func level(_ value: UInt8) -> Bool? {
            value >= 200 ? true : value <= 55 ? false : nil
        }
        guard let red = level(pixel.red), let green = level(pixel.green), let blue = level(pixel.blue) else {
            return nil
        }
        return colours.firstIndex(of: Colour(red: red, green: green, blue: blue))
    }

    /// Whether a pixel is a strong colour that is no digit: two marks blended, as when one picture shows through
    /// another. Text and the terminal's background are greys or dark, never this.
    static func isBlend(_ pixel: Pixel) -> Bool {
        let high = max(pixel.red, pixel.green, pixel.blue)
        let low = min(pixel.red, pixel.green, pixel.blue)
        return digit(pixel) == nil && high >= 120 && high - low >= 80
    }
}
#endif
