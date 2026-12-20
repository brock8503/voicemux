import Foundation

/// The client size VoiceMux sends tmux: the screen's columns, and rows a `factor` taller than the rows it shows, so a
/// program whose live region is taller than the screen (Claude Code's Ink) redraws it in place instead of clearing
/// and reprinting it. On the alternate screen, a full-screen program gets the rows between the breadcrumbs and the
/// toolbar's keys instead (`altRows`), since it draws exactly that many. A window that shows more than one pane
/// (`isSplit`: split, unzoomed) gets the screen's own rows. The terminal width (`widthPercent`) widens the columns.
struct TmuxClientSizePolicy: Equatable, Sendable {
    static let defaultFactor: Double = 2.5
    static let factorRange: ClosedRange<Double> = 1.0...4.0

    /// Whether the tall screen is on: in every build. A DEBUG launch with `VOICEMUX_TALL_SCREEN=0` turns it off, for
    /// tests of today's size (`isEnabled(launchValue:)`). Read from the launch's environment each time, so an
    /// in-process test's new launch (`TestReset` reloads the environment) can turn it off or on again.
    #if DEBUG
    static var tallScreenEnabled: Bool {
        isEnabled(launchValue: VoiceMuxProcessEnvironment.current["VOICEMUX_TALL_SCREEN"])
    }
    #else
    static let tallScreenEnabled = true
    #endif

    /// On unless the launch's `VOICEMUX_TALL_SCREEN` is `0`.
    static func isEnabled(launchValue: String?) -> Bool {
        launchValue != "0"
    }

    /// The rows the screen shows, without its chrome.
    let visibleRows: UInt32
    /// The screen's own columns; tmux gets them widened by `widthPercent` (`clientSize`).
    let columns: UInt32
    /// How much taller than `visibleRows` tmux's screen is; 1 is the screen's own size.
    let factor: Double
    /// The rows a full-screen program gets on the alternate screen.
    let altRows: UInt32?
    let focusedPaneOnAlternateScreen: Bool
    /// The shown window shows more than one pane (split and unzoomed): the screen's own rows, not the tall ones.
    let isSplit: Bool
    /// The keyboard covers the terminal's bottom (`TmuxScreenModel.noteBottomCover`): `altRows` are the rows above it.
    let isKeyboardCovering: Bool
    /// How wide tmux's screen is, as a percent of `columns` (`TerminalSettings.terminalWidthPercent`); 100 is the
    /// screen's own width.
    let widthPercent: Int

    init(
        visibleRows: UInt32,
        columns: UInt32,
        factor: Double,
        altRows: UInt32? = nil,
        focusedPaneOnAlternateScreen: Bool = false,
        isSplit: Bool = false,
        isKeyboardCovering: Bool = false,
        widthPercent: Int = 100
    ) {
        self.visibleRows = visibleRows
        self.columns = columns
        self.factor = factor
        self.altRows = altRows
        self.focusedPaneOnAlternateScreen = focusedPaneOnAlternateScreen
        self.isSplit = isSplit
        self.isKeyboardCovering = isKeyboardCovering
        self.widthPercent = widthPercent
    }

    /// The `columns` at `percent` of their width, rounded down; never fewer than `columns`.
    static func widenedColumns(_ columns: UInt32, percent: Int) -> UInt32 {
        guard percent > 100 else { return columns }
        let widened = UInt64(columns) * UInt64(percent) / 100
        return UInt32(min(widened, UInt64(UInt32.max)))
    }

    /// The factor in use: the setting's, clamped to `factorRange`, when the tall screen is `enabled`; else 1.
    static func effectiveFactor(setting: Double, enabled: Bool) -> Double {
        guard enabled, setting.isFinite else { return 1 }
        return min(max(setting, factorRange.lowerBound), factorRange.upperBound)
    }

    /// Whether tmux's screen is taller than the one shown.
    var isTall: Bool { rows > visibleRows }

    /// Whether the alternate screen's rows are the ones sent: with the tall screen in use (a factor over 1), and,
    /// the tall screen on or off, while the keyboard covers the terminal's bottom, so a full-screen program fits above
    /// it: the one exception to the keyboard never resizing tmux. At today's size with the keyboard down a full-screen
    /// program gets today's rows. In a split they still are, as they are never more than the rows shown.
    var usesAltRows: Bool {
        focusedPaneOnAlternateScreen && rowsOnAlternateScreen != nil
    }

    /// The rows a full-screen program gets once tmux has its size (`altRows`, when `usesAltRows` would send them),
    /// whether the focused pane is on its alternate screen yet or not; nil when it gets the rows tmux has, as at
    /// today's size with the keyboard down. A program draws its first frames at the rows it had, until then.
    var rowsOnAlternateScreen: UInt32? {
        guard let altRows, altRows > 0, factor.isFinite, factor > 1 || isKeyboardCovering else { return nil }
        return altRows
    }

    var rows: UInt32 {
        if usesAltRows, let altRows { return altRows }
        if isSplit { return visibleRows }
        let factor = factor.isFinite ? max(factor, 1) : 1
        // A hair under, so a product a rounding error past a whole row (1.1 x 10) isn't a row taller.
        let tall = (factor * Double(visibleRows) - 1e-9).rounded(.up)
        return max(visibleRows, UInt32(min(tall, Double(UInt16.max))))
    }

    /// The rows a full-screen program gets: whole rows from tmux's first row, which sits `gridShift` points below
    /// the terminal's top edge (`TerminalTopOverscan.gridShift`), down to the toolbar's keys, `toolbarTopPadding`
    /// points below the terminal's `viewportHeight` (`GhosttyTerminalCoverModel.toolbarTopPadding`), so the last
    /// row ends above them; no more than `visibleRows`, and at least one. Nil without a row height.
    static func altRows(
        viewportHeight: Double,
        cellHeight: Double,
        gridShift: Double,
        toolbarTopPadding: Double,
        visibleRows: UInt32
    ) -> UInt32? {
        guard cellHeight.isFinite, cellHeight > 0, viewportHeight.isFinite, visibleRows > 0 else { return nil }
        let shift = gridShift.isFinite ? max(gridShift, 0) : 0
        let padding = toolbarTopPadding.isFinite ? max(toolbarTopPadding, 0) : 0
        // A hair over, so a span a rounding error short of a whole row still counts it.
        let fit = ((viewportHeight + padding - shift) / cellHeight + 1e-6).rounded(.down)
        guard fit.isFinite else { return nil }
        return min(visibleRows, UInt32(min(max(fit, 1), Double(UInt16.max))))
    }

    var clientSize: TmuxSessionController.ClientSize {
        TmuxSessionController.ClientSize(cols: Self.widenedColumns(columns, percent: widthPercent), rows: rows)
    }
}
