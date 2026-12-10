import CoreGraphics
import UIKit
import XCTest
@testable import VoiceMux

final class GhosttyPhoneChromeLayoutTests: XCTestCase {
    func testToolbarKeysKeepTheirWidthAndAPageHoldsAsManyAsFit() {
        XCTAssertEqual(GhosttyKeyboardChromeSizing.keysPerPage(width: 0, keyWidth: 44, spacing: 2), 3)
        XCTAssertEqual(GhosttyKeyboardChromeSizing.keysPerPage(width: 274, keyWidth: 44, spacing: 2), 6)
        XCTAssertEqual(GhosttyKeyboardChromeSizing.keysPerPage(width: 273, keyWidth: 44, spacing: 2), 5)
        XCTAssertEqual(GhosttyKeyboardChromeSizing.keysPerPage(width: 20, keyWidth: 44, spacing: 2), 1)
    }

    private func item(_ action: InputSurfaceItem.Action, label: String, origin: InputSurfaceItem.Origin = .tmux) -> InputSurfaceItem {
        InputSurfaceItem(id: label, label: label, symbol: nil, origin: origin, action: action)
    }

    private func alias(_ label: String) -> InputSurfaceItem {
        item(.alias(TmuxAlias(name: "a", label: label, symbol: nil, hint: nil, action: .send([.text("x")]), sourceText: "x")), label: label)
    }

    /// Seven points a character, as a monospaced 12 pt label is.
    private let measure: (String) -> CGFloat = { CGFloat($0.count) * 7 }

    func testBuiltInKeysKeepTheirFixedWidth() {
        for key in TerminalToolbarKey.allCases where key != .history {
            let builtIn = item(.key(key), label: key.toolbarTitle, origin: .builtIn)
            XCTAssertEqual(
                GhosttyKeyboardChromeSizing.toolbarItemWidth(builtIn, keyWidth: 44, measure: { _ in 500 }), 44,
                key.rawValue
            )
        }
    }

    /// Shell history is a menu: its label and its chevron, as wide as they need.
    func testShellHistoryHasRoomForItsChevron() {
        let history = item(.key(.history), label: TerminalToolbarKey.history.toolbarTitle, origin: .builtIn)
        let width = GhosttyKeyboardChromeSizing.toolbarItemWidth(history, keyWidth: 44, measure: measure)
        XCTAssertEqual(
            width,
            4 * 7 + GhosttyKeyboardChromeSizing.toolbarMenuChevronWidth
                + GhosttyKeyboardChromeSizing.toolbarLabelPadding * 2
        )
        XCTAssertGreaterThan(width, 44)
    }

    func testTextLabelGrowsToFitUpToSixteenCharacters() {
        let padding = GhosttyKeyboardChromeSizing.toolbarLabelPadding * 2
        XCTAssertEqual(GhosttyKeyboardChromeSizing.toolbarItemWidth(alias("hi"), keyWidth: 44, measure: measure), 44)
        XCTAssertEqual(
            GhosttyKeyboardChromeSizing.toolbarItemWidth(alias("compact"), keyWidth: 44, measure: measure),
            7 * 7 + padding
        )
        XCTAssertEqual(
            GhosttyKeyboardChromeSizing.toolbarItemWidth(alias("abcdefghijklmnop"), keyWidth: 44, measure: measure),
            16 * 7 + padding
        )
        XCTAssertEqual(
            GhosttyKeyboardChromeSizing.toolbarItemWidth(alias("a shortcut titled at length"), keyWidth: 44, measure: measure),
            16 * 7 + padding,
            "a longer label is cut at sixteen characters' width"
        )
        // A key tmux relabels is measured as text too.
        let relabelled = item(.key(.escape), label: "escape key")
        XCTAssertEqual(
            GhosttyKeyboardChromeSizing.toolbarItemWidth(relabelled, keyWidth: 44, measure: measure), 10 * 7 + padding
        )
    }

    /// A menu's label has its chevron beside it, so it takes the chevron's room on top of the label's.
    func testMenuMakesRoomForItsChevron() {
        let padding = GhosttyKeyboardChromeSizing.toolbarLabelPadding * 2
        let chevron = GhosttyKeyboardChromeSizing.toolbarMenuChevronWidth
        XCTAssertGreaterThan(chevron, 0)
        let menu = item(.menu(TmuxMenu(name: "git", label: "g", symbol: nil, entries: [])), label: "g")
        XCTAssertEqual(GhosttyKeyboardChromeSizing.toolbarItemWidth(menu, keyWidth: 44, measure: measure), 44)
        let wide = item(.menu(TmuxMenu(name: "git", label: "compact", symbol: nil, entries: [])), label: "compact")
        XCTAssertEqual(
            GhosttyKeyboardChromeSizing.toolbarItemWidth(wide, keyWidth: 44, measure: measure), 7 * 7 + chevron + padding
        )
    }

    /// With every item a key's width, the pages hold what `keysPerPage` says; a wide item takes more room.
    func testToolbarPagesFillByItemWidth() {
        let keys = Array(repeating: CGFloat(44), count: 12)
        XCTAssertEqual(GhosttyKeyboardChromeSizing.toolbarPages(itemWidths: keys, width: 274, spacing: 2).map(\.count), [6, 6])
        XCTAssertEqual(GhosttyKeyboardChromeSizing.toolbarPages(itemWidths: keys, width: 273, spacing: 2).map(\.count), [5, 5, 2])
        XCTAssertEqual(GhosttyKeyboardChromeSizing.toolbarPages(itemWidths: keys, width: 0, spacing: 2).map(\.count), [3, 3, 3, 3])
        XCTAssertEqual(
            GhosttyKeyboardChromeSizing.toolbarPages(itemWidths: [44, 128, 44, 44, 44], width: 274, spacing: 2),
            [0..<4, 4..<5]
        )
        XCTAssertEqual(
            GhosttyKeyboardChromeSizing.toolbarPages(itemWidths: [44, 300, 44], width: 274, spacing: 2),
            [0..<1, 1..<2, 2..<3],
            "an item wider than a page has one to itself"
        )
        XCTAssertEqual(GhosttyKeyboardChromeSizing.toolbarPages(itemWidths: [], width: 274, spacing: 2), [])
    }

    /// A key draws its label, tmux's when tmux relabels it, and keeps its name for VoiceOver; an alias is its label.
    /// The key group hugs its keys: their widths, the gaps between them and its padding either side.
    func testKeyGroupIsOnlyAsWideAsItsKeys() {
        let compact = GhosttyKeyboardChromeSizing.keyGroupNaturalWidth(
            itemWidths: Array(repeating: 40, count: 5), spacing: 1, padding: 3
        )
        XCTAssertEqual(compact, 210)
        let regular = GhosttyKeyboardChromeSizing.keyGroupNaturalWidth(itemWidths: [44, 128, 44], spacing: 2, padding: 5)
        XCTAssertEqual(regular, 230)
        XCTAssertEqual(GhosttyKeyboardChromeSizing.keyGroupNaturalWidth(itemWidths: [44], spacing: 2, padding: 5), 54)
        XCTAssertEqual(GhosttyKeyboardChromeSizing.keyGroupNaturalWidth(itemWidths: [], spacing: 2, padding: 5), 10)
    }

    func testToolbarItemTitlesAndAccessibilityLabels() {
        let relabelled = item(.key(.escape), label: "⎋")
        XCTAssertEqual(relabelled.label, "⎋")
        XCTAssertEqual(GhosttyKeyboardChromeSizing.toolbarItemAccessibilityLabel(relabelled), "Escape")
        XCTAssertEqual(GhosttyKeyboardChromeSizing.toolbarItemAccessibilityLabel(alias("hi")), "hi")
        let builtIn = item(.key(.control), label: TerminalToolbarKey.control.toolbarTitle, origin: .builtIn)
        XCTAssertEqual(GhosttyKeyboardChromeSizing.toolbarItemAccessibilityLabel(builtIn), "Control")
    }

    func testEveryToolbarKeyLabelFitsAToolbarKey() {
        let font = UIFont.systemFont(ofSize: GhosttyKeyboardChromeSizing.keyLabelFontSize, weight: .semibold)
        for key in TerminalToolbarKey.allCases {
            let width = (key.toolbarTitle as NSString).size(withAttributes: [.font: font]).width
            XCTAssertLessThanOrEqual(width, GhosttyKeyboardChromeSizing.compactToolbarKeyWidth, key.toolbarTitle)
        }
    }

    func testEveryToolbarKeyLabelFitsACompactKeyWithoutShrinking() {
        let font = UIFont.systemFont(ofSize: GhosttyKeyboardChromeSizing.keyLabelFontSize, weight: .semibold)
        for key in TerminalToolbarKey.allCases {
            let width = (key.toolbarTitle as NSString).size(withAttributes: [.font: font]).width
            XCTAssertLessThanOrEqual(width, GhosttyKeyboardChromeSizing.compactDockButtonWidth, key.toolbarTitle)
        }
    }

    func testNarrowPortraitUsesCompactChrome() {
        let layout = GhosttyPhoneChromeLayout(
            screenSize: CGSize(width: 390, height: 844)
        )

        XCTAssertTrue(layout.isCompact)
        XCTAssertEqual(layout.surfaceHorizontalPadding, 8)
        XCTAssertEqual(layout.bottomPadding, 2)
    }

    func testWidePortraitUsesExpandedChrome() {
        let layout = GhosttyPhoneChromeLayout(
            screenSize: CGSize(width: 430, height: 932)
        )

        XCTAssertFalse(layout.isCompact)
        XCTAssertEqual(layout.surfaceHorizontalPadding, 12)
        XCTAssertEqual(layout.bottomPadding, 4)
    }

    func testLandscapeUsesCompactChromeWithoutKeyboard() {
        let layout = GhosttyPhoneChromeLayout(
            screenSize: CGSize(width: 844, height: 390)
        )

        XCTAssertTrue(layout.isLandscape)
        XCTAssertTrue(layout.isCompact)
        XCTAssertEqual(layout.surfaceHorizontalPadding, 8)
        XCTAssertEqual(layout.bottomPadding, 2)
    }

    func testKeyboardFrameInsideScreenIsVisible() {
        XCTAssertTrue(
            GhosttySoftwareKeyboardVisibility.isVisible(
                frameEnd: CGRect(x: 0, y: 544, width: 390, height: 300),
                screenBounds: CGRect(x: 0, y: 0, width: 390, height: 844)
            )
        )
    }

    func testKeyboardFrameReportsVisibleOverlapHeight() {
        XCTAssertEqual(
            GhosttySoftwareKeyboardVisibility.visibleOverlapHeight(
                frameEnd: CGRect(x: 0, y: 544, width: 390, height: 300),
                screenBounds: CGRect(x: 0, y: 0, width: 390, height: 844)
            ),
            300
        )
    }

    func testKeyboardFrameAtBottomEdgeIsHidden() {
        XCTAssertFalse(
            GhosttySoftwareKeyboardVisibility.isVisible(
                frameEnd: CGRect(x: 0, y: 844, width: 390, height: 300),
                screenBounds: CGRect(x: 0, y: 0, width: 390, height: 844)
            )
        )
    }

    func testKeyboardFrameAtBottomEdgeReportsNoOverlapHeight() {
        XCTAssertEqual(
            GhosttySoftwareKeyboardVisibility.visibleOverlapHeight(
                frameEnd: CGRect(x: 0, y: 844, width: 390, height: 300),
                screenBounds: CGRect(x: 0, y: 0, width: 390, height: 844)
            ),
            0
        )
    }

    func testZeroHeightKeyboardFrameIsHiddenForHardwareKeyboard() {
        XCTAssertFalse(
            GhosttySoftwareKeyboardVisibility.isVisible(
                frameEnd: CGRect(x: 0, y: 844, width: 390, height: 0),
                screenBounds: CGRect(x: 0, y: 0, width: 390, height: 844)
            )
        )
    }

    func testKeyboardFrameVisibilityUsesScreenBoundsMaxYForRotation() {
        XCTAssertTrue(
            GhosttySoftwareKeyboardVisibility.isVisible(
                frameEnd: CGRect(x: 0, y: 190, width: 844, height: 200),
                screenBounds: CGRect(x: 0, y: 0, width: 844, height: 390)
            )
        )
    }

    func testKeyboardChromeReplacementHeightExcludesBottomSafeArea() {
        XCTAssertEqual(
            GhosttyKeyboardChromeSizing.keyboardReplacementHeight(
                keyboardOverlapHeight: 308,
                bottomSafeAreaHeight: 34
            ),
            274
        )
    }

    func testBottomChromeReservationTracksSettledChromeHeight() {
        var reservation = GhosttyBottomChromeReservation()

        XCTAssertEqual(reservation.layoutHeight(fallback: 52), 52)
        XCTAssertTrue(reservation.observe(renderedHeight: 91.2, isTransient: false))
        XCTAssertEqual(reservation.settledHeight, 92)
        XCTAssertEqual(reservation.layoutHeight(fallback: 52), 92)
    }

    func testBottomChromeReservationIgnoresTransientDictationHeight() {
        var reservation = GhosttyBottomChromeReservation()
        reservation.observe(renderedHeight: 124, isTransient: false)

        XCTAssertFalse(reservation.observe(renderedHeight: 54, isTransient: true))
        XCTAssertEqual(reservation.settledHeight, 124)
    }

    func testBottomChromeReservationAdoptsFinalComposerHeightAfterDictation() {
        var reservation = GhosttyBottomChromeReservation()
        reservation.observe(renderedHeight: 92, isTransient: false)
        reservation.observe(renderedHeight: 54, isTransient: true)

        XCTAssertTrue(reservation.observe(renderedHeight: 138, isTransient: false))
        XCTAssertEqual(reservation.settledHeight, 138)
    }

    func testBottomChromeReservationAdoptsHeightRenderedDuringDictationOnceItEnds() {
        // The agent's dock comes in while dictation holds the chrome height; no later render follows.
        var reservation = GhosttyBottomChromeReservation()
        reservation.observe(renderedHeight: 92, isTransient: false)
        XCTAssertFalse(reservation.observe(renderedHeight: 144, isTransient: true))

        reservation.endTransient()
        XCTAssertTrue(reservation.settleAfterTransient())
        XCTAssertEqual(reservation.settledHeight, 144)
        XCTAssertFalse(reservation.settleAfterTransient())
    }

    func testBottomChromeReservationPrefersRenderAfterTransientOverOneDuringIt() {
        // Dictation renders a taller chrome, then the chrome comes back to the reserved height as it ends.
        var reservation = GhosttyBottomChromeReservation()
        reservation.observe(renderedHeight: 92, isTransient: false)
        XCTAssertFalse(reservation.observe(renderedHeight: 132, isTransient: true))

        reservation.endTransient()
        XCTAssertFalse(reservation.observe(renderedHeight: 92, isTransient: false), "No resize: same height as before")
        XCTAssertFalse(reservation.settleAfterTransient(), "The fresh render wins over the transient one")
        XCTAssertEqual(reservation.settledHeight, 92)
    }

    func testBottomChromeReservationSettlesOnlyAfterTransientEnds() {
        var reservation = GhosttyBottomChromeReservation()
        reservation.observe(renderedHeight: 92, isTransient: false)
        reservation.observe(renderedHeight: 144, isTransient: true)

        XCTAssertFalse(reservation.settleAfterTransient())
        XCTAssertEqual(reservation.settledHeight, 92)
    }

    func testDictationMeterUsesMaximumWidthOnWideCenterLane() {
        let count = GhosttyComposerDictationMeterSizing.visibleBarCount(
            availableWidth: 300,
            sampleCount: GhosttyComposerAudioLevelModel.historyCapacity
        )

        XCTAssertEqual(count, 49)
    }

    func testDictationMeterFollowsTargetWidthInPortraitCenterLane() {
        let count = GhosttyComposerDictationMeterSizing.visibleBarCount(
            availableWidth: 240,
            sampleCount: GhosttyComposerAudioLevelModel.historyCapacity
        )

        XCTAssertEqual(count, 46)
    }

    func testDictationMeterAdaptsBarCountToCenterLane() {
        let count = GhosttyComposerDictationMeterSizing.visibleBarCount(
            availableWidth: 200,
            sampleCount: GhosttyComposerAudioLevelModel.historyCapacity
        )

        XCTAssertEqual(count, 38)
    }

    func testDictationMeterPreservesControlBreathingRoomInCompactLane() {
        let count = GhosttyComposerDictationMeterSizing.visibleBarCount(
            availableWidth: 160,
            sampleCount: GhosttyComposerAudioLevelModel.historyCapacity
        )
        XCTAssertEqual(count, 30)
    }

    func testDictationMeterNeverInventsMoreBarsThanHistoryContains() {
        XCTAssertEqual(
            GhosttyComposerDictationMeterSizing.visibleBarCount(
                availableWidth: 240,
                sampleCount: 12
            ),
            12
        )
    }
}

/// The wait after a transient phase for the chrome's next render, with its fallback.
@MainActor final class GhosttyBottomChromeSettleFallbackTests: XCTestCase {
    func testSettlesAfterTheFallbackDelayWhenNoRenderComes() async {
        let clock = AgentManualSleep()
        var delays: [Duration] = []
        let fallback = GhosttyBottomChromeSettleFallback(sleep: { delay in
            delays.append(delay)
            await clock.sleep(delay)
        })
        var settles = 0

        fallback.arm { settles += 1 }
        let armed = await clock.reached(1)
        XCTAssertTrue(armed)
        XCTAssertEqual(settles, 0, "settled before the fallback delay")

        clock.fireAll()
        let settled = await agentWaitUntil { settles == 1 }
        XCTAssertTrue(settled)
        XCTAssertEqual(delays, [GhosttyBottomChromeSettleFallback.fallbackDelay])
        XCTAssertGreaterThanOrEqual(GhosttyBottomChromeSettleFallback.fallbackDelay, .milliseconds(100))
        XCTAssertLessThanOrEqual(GhosttyBottomChromeSettleFallback.fallbackDelay, .milliseconds(150))
    }

    func testARenderBeforeTheDelayCancelsTheFallback() async {
        let clock = AgentManualSleep()
        let fallback = GhosttyBottomChromeSettleFallback(sleep: clock.sleep)
        var settles = 0
        fallback.arm { settles += 1 }
        _ = await clock.reached(1)

        fallback.cancel()
        clock.fireAll()
        for _ in 0..<20 { await Task.yield() }

        XCTAssertEqual(settles, 0)
    }

    func testArmingAgainReplacesTheEarlierFallback() async {
        let clock = AgentManualSleep()
        let fallback = GhosttyBottomChromeSettleFallback(sleep: clock.sleep)
        var settled: [String] = []
        fallback.arm { settled.append("first") }
        fallback.arm { settled.append("second") }
        _ = await clock.reached(2)

        clock.fireAll()
        let done = await agentWaitUntil { !settled.isEmpty }
        XCTAssertTrue(done)
        for _ in 0..<20 { await Task.yield() }

        XCTAssertEqual(settled, ["second"])
    }

    /// Touch areas meet halfway across each gap and take the group's padding at the ends; an end control
    /// narrower than 44 points reaches past the padding until it is 44 across, and the rest of the row is unmoved.
    func testToolbarTouchInsetsMeetInTheGapsAndReach44AtTheEnds() {
        let keys = GhosttyKeyboardChromeSizing.touchInsets(widths: [40, 40, 40, 72], spacing: 1, edge: 3)
        XCTAssertEqual(keys.map(\.leading), [3.5, 0.5, 0.5, 0.5])
        XCTAssertEqual(keys.map(\.trailing), [0.5, 0.5, 0.5, 3])
        XCTAssertEqual(40 + keys[0].leading + keys[0].trailing, 44)
        let overflow = GhosttyTouchInsets.overflow(keys, edge: 3)
        XCTAssertEqual(overflow.leading, 0.5)
        XCTAssertEqual(overflow.trailing, 0)

        let dock = GhosttyKeyboardChromeSizing.touchInsets(widths: [35, 35], spacing: 1, edge: 3)
        XCTAssertEqual(dock, [GhosttyTouchInsets(leading: 8.5, trailing: 0.5), GhosttyTouchInsets(leading: 0.5, trailing: 8.5)])
        XCTAssertEqual(GhosttyTouchInsets.overflow(dock, edge: 3).leading, 5.5)

        let wide = GhosttyKeyboardChromeSizing.touchInsets(widths: [44, 44], spacing: 2, edge: 5)
        XCTAssertEqual(wide, [GhosttyTouchInsets(leading: 5, trailing: 1), GhosttyTouchInsets(leading: 1, trailing: 5)])
        XCTAssertEqual(GhosttyTouchInsets.overflow(wide, edge: 5).trailing, 0)
        XCTAssertEqual(GhosttyKeyboardChromeSizing.touchInsets(widths: [30], spacing: 1, edge: 3), [GhosttyTouchInsets(leading: 7, trailing: 7)])
        XCTAssertEqual(GhosttyKeyboardChromeSizing.touchInsets(widths: [], spacing: 1, edge: 3), [])
    }
}
