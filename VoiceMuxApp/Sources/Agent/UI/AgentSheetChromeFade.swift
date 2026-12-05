import CoreGraphics

/// How visible the terminal's location row and the voice screen's own copy of it are while the agent's sheet moves
/// between the voice screen's height and the drawer's: never both at once. Dragging voice down, the sheet's copy
/// fades out over the start of the drag, and the terminal's fades in only once the sheet's is gone, over a later
/// stretch; dragging up does the reverse.
struct AgentSheetChromeFade: Equatable {
    /// The voice screen's copy, in the sheet.
    let sheet: Double
    /// The terminal's own, above the sheet.
    let terminal: Double

    /// The stretches of the drag, from the voice screen's height (0) to the drawer's (1), that the two fade over.
    /// They don't overlap.
    static let sheetFadesOut: ClosedRange<Double> = 0...0.3
    static let terminalFadesIn: ClosedRange<Double> = 0.4...0.7

    /// The voice screen at rest: only the sheet's copy.
    static let voice = AgentSheetChromeFade(sheet: 1, terminal: 0)
    /// The drawer, or no sheet: only the terminal's.
    static let terminalOnly = AgentSheetChromeFade(sheet: 0, terminal: 1)

    init(sheet: Double, terminal: Double) {
        self.sheet = sheet
        self.terminal = terminal
    }

    init(progress: Double) {
        let p = min(max(progress, 0), 1)
        sheet = 1 - Self.fraction(of: p, through: Self.sheetFadesOut)
        terminal = Self.fraction(of: p, through: Self.terminalFadesIn)
    }

    /// The fade for a sheet whose top is at `sheetTop`. The drawer has no copy of its own, so while it shows only
    /// the terminal's fades. `largeTop` is the highest the voice screen has been, when known; the medium detent
    /// stops about halfway down the screen, the large one just under the status bar.
    init(sheetTop: CGFloat, showsVoice: Bool, largeTop: CGFloat?, screenHeight: CGFloat) {
        let mediumTop = (screenHeight * 0.5).rounded()
        let progress = Self.progress(
            sheetTop: sheetTop, largeTop: largeTop ?? (screenHeight * 0.07).rounded(), mediumTop: mediumTop
        )
        let fade = AgentSheetChromeFade(progress: progress)
        self = showsVoice ? fade : AgentSheetChromeFade(sheet: 0, terminal: fade.terminal)
    }

    /// How far down the sheet's top is, from the voice screen's height to the drawer's.
    static func progress(sheetTop: CGFloat, largeTop: CGFloat, mediumTop: CGFloat) -> Double {
        guard mediumTop > largeTop else { return 0 }
        return min(max(Double((sheetTop - largeTop) / (mediumTop - largeTop)), 0), 1)
    }

    private static func fraction(of p: Double, through range: ClosedRange<Double>) -> Double {
        min(max((p - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1)
    }
}
