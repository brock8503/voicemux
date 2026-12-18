import SwiftUI
import UIKit

/// How tall the composer's text may grow before it scrolls inside.
enum GhosttyComposerHeightLimit {
    /// The field's one idle line and the room above and below it.
    static let idleTextHeight: CGFloat = 36
    /// The most lines the text shows before it scrolls, where no stops apply: the agent's composer, and the
    /// terminal's in landscape.
    static let defaultLines: CGFloat = 6

    /// `defaultLines` of `font` and the room above and below them.
    static func defaultCap(font: UIFont, verticalInsets: CGFloat) -> CGFloat {
        ceil((font.lineHeight * defaultLines) + verticalInsets)
    }

    /// The agent drawer's cap: `defaultLines` at the default text size, so larger text scrolls inside sooner and
    /// the bar stays above the keyboard (six lines of AX XXXL text ran its Send under it). Never under two lines of
    /// `font`, nor over `defaultLines` of it.
    static func drawerCap(font: UIFont, verticalInsets: CGFloat) -> CGFloat {
        let reference = defaultCap(
            font: font.withSize(VoiceMuxFontScale.referenceBodySize), verticalInsets: verticalInsets
        )
        let twoLines = ceil((font.lineHeight * 2) + verticalInsets)
        return min(defaultCap(font: font, verticalInsets: verticalInsets), max(twoLines, reference))
    }
}

/// The terminal composer's height in portrait (user, 2026-12-17). It opens at one line and grows with its text
/// until it and the keyboard below it fill `share` of the screen, three quarters at first. A drag on the handle
/// moves `share` with the finger between three quarters and half, and stops at half; a drag that starts with the
/// composer at half or lower hides the keyboard, as before. New text pushes `share` back up. With the keyboard
/// hidden the composer alone stops at the screen's middle.
struct GhosttyComposerHeightStops: Equatable {
    enum DragResult: Equatable {
        /// The drag moved `share`.
        case resized
        /// The drag is the handle's own: hide the keyboard.
        case passedOn
    }

    static let low: CGFloat = 0.5
    static let high: CGFloat = 0.75

    var share: CGFloat = high
    /// The share the drag under way started from; nil between drags and for a drag passed on.
    private var dragStart: CGFloat?

    /// Portrait only; landscape keeps `GhosttyComposerHeightLimit.defaultLines`.
    static func applies(to screen: CGSize) -> Bool {
        screen.height > screen.width
    }

    /// The share the text's cap is worked out from: `share` over the keyboard, half with it hidden.
    func capShare(isKeyboardVisible: Bool) -> CGFloat {
        isKeyboardVisible ? share : Self.low
    }

    /// The most the text may take. The bar grows up from `barBottom` (the keyboard's top while it is up), and
    /// its top may rise until the bar and everything below it fill `share` of the screen; `chrome` is the bar's
    /// height less its text. Never below the idle line; nil before the bar is placed.
    static func textCap(screenHeight: CGFloat, share: CGFloat, barBottom: CGFloat, chrome: CGFloat) -> CGFloat? {
        guard barBottom > 0, screenHeight > 0 else { return nil }
        return max(GhosttyComposerHeightLimit.idleTextHeight, barBottom - (screenHeight * (1 - share)) - chrome)
    }

    /// Follows a drag of the handle `downward` points (negative is up). `shownShare` is how much of the screen
    /// the bar and the keyboard fill now. A drag that starts at half or lower, going down, is passed on.
    mutating func follow(downward: CGFloat, shownShare: CGFloat, screenHeight: CGFloat) -> DragResult {
        guard screenHeight > 0 else { return .passedOn }
        let start: CGFloat
        if let dragStart {
            start = dragStart
        } else {
            let shown = min(share, shownShare)
            if downward > 0, shown <= Self.low + (1 / screenHeight) { return .passedOn }
            start = shown
            dragStart = start
        }
        // A small bar dragged slightly up first clamps to half; unseen, since the stop sits above the bar and
        // only new text lifts the bar.
        share = min(Self.high, max(Self.low, start - (downward / screenHeight)))
        return .resized
    }

    mutating func endDrag() {
        dragStart = nil
    }

    /// The text grew `points` taller: `share` rises as much, up to three quarters.
    mutating func textGrew(by points: CGFloat, screenHeight: CGFloat) {
        guard points > 0, screenHeight > 0 else { return }
        share = min(Self.high, share + (points / screenHeight))
    }
}

/// One composer's stops and what they are worked out from: where the bar sits, the screen, the text's height.
@MainActor
@Observable
final class GhosttyComposerHeightStopsModel {
    var stops = GhosttyComposerHeightStops()
    @ObservationIgnored var barFrame: CGRect = .zero
    @ObservationIgnored var screenSize: CGSize = .zero
    /// Off for a bar without stops (the agent's composer): its drags and text then leave the share alone.
    @ObservationIgnored var isEnabled = false
    @ObservationIgnored private var lastTextHeight: CGFloat = 0

    var applies: Bool { isEnabled && GhosttyComposerHeightStops.applies(to: screenSize) }

    func follow(downward: CGFloat) -> GhosttyComposerHeightStops.DragResult {
        guard applies, barFrame.height > 0 else { return .passedOn }
        let shown = (screenSize.height - barFrame.minY) / screenSize.height
#if DEBUG || VOICEMUX_LIVE_UI_TESTING
        let before = stops.share
        defer { countTurn(from: before, to: stops.share) }
#endif
        return stops.follow(downward: downward, shownShare: shown, screenHeight: screenSize.height)
    }

#if DEBUG || VOICEMUX_LIVE_UI_TESTING
    /// For UI tests: how often a drag's share turned back on itself, which a drag one way never should.
    private(set) var dragTurns = 0
    @ObservationIgnored private var lastStep: CGFloat = 0

    private func countTurn(from before: CGFloat, to after: CGFloat) {
        let step = after - before
        guard step != 0 else { return }
        if step * lastStep < 0 { dragTurns += 1 }
        lastStep = step
    }
#endif

    func endDrag() {
        stops.endDrag()
#if DEBUG || VOICEMUX_LIVE_UI_TESTING
        lastStep = 0
#endif
    }

    /// The text, typed or dictated, measures `height`: growth pushes the share back up.
    func textHeightChanged(to height: CGFloat) {
        defer { lastTextHeight = height }
        guard applies, lastTextHeight > 0, height > lastTextHeight else { return }
        let grown = height - lastTextHeight
        withAnimation(.smooth(duration: 0.25)) { stops.textGrew(by: grown, screenHeight: screenSize.height) }
    }
}

private struct ComposerTextCapKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

/// The most a bar without stops may take, text and all, and the least its text keeps (`composerRoom`).
struct GhosttyComposerRoom: Equatable {
    var height: CGFloat
    var minimumText: CGFloat
}

private struct ComposerRoomKey: EnvironmentKey {
    static let defaultValue: GhosttyComposerRoom? = nil
}

private struct ComposerHeightStopsKey: EnvironmentKey {
    static let defaultValue: GhosttyComposerHeightStopsModel? = nil
}

extension EnvironmentValues {
    /// The most the composer's text may take, from `composerHeightStops` or set around the bar; nil for six lines.
    var composerTextCap: CGFloat? {
        get { self[ComposerTextCapKey.self] }
        set { self[ComposerTextCapKey.self] = newValue }
    }

    /// The room the bar has where its stops don't apply (the drawer's, under its top bar and over the keyboard):
    /// its text stops growing where the whole bar would pass it.
    var composerRoom: GhosttyComposerRoom? {
        get { self[ComposerRoomKey.self] }
        set { self[ComposerRoomKey.self] = newValue }
    }

    /// The stops the composer's text tells its height to, when they apply.
    var composerHeightStops: GhosttyComposerHeightStopsModel? {
        get { self[ComposerHeightStopsKey.self] }
        set { self[ComposerHeightStopsKey.self] = newValue }
    }
}

private struct ComposerTextHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

extension View {
    /// Marks the composer's text, so `composerHeightStops` can tell it from the rest of the bar.
    func composerTextHeightProbe() -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: ComposerTextHeightKey.self, value: proxy.size.height)
            }
        }
    }

    /// Sets `composerTextCap` for the bar's text from `model` and where the bar sits, when `isEnabled`.
    func composerHeightStops(
        _ model: GhosttyComposerHeightStopsModel, isEnabled: Bool, isKeyboardVisible: Bool
    ) -> some View {
        modifier(GhosttyComposerHeightStopsModifier(
            model: model, isEnabled: isEnabled, isKeyboardVisible: isKeyboardVisible
        ))
    }
}

private struct GhosttyComposerHeightStopsModifier: ViewModifier {
    let model: GhosttyComposerHeightStopsModel
    let isEnabled: Bool
    let isKeyboardVisible: Bool
    /// A cap set around the bar (the drawer's), kept where the stops don't apply.
    @Environment(\.composerTextCap) private var outerCap
    @Environment(\.composerRoom) private var room
    @State private var barFrame: CGRect = .zero
    @State private var textHeight: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .environment(\.composerTextCap, cap ?? [outerCap, roomCap].compactMap { $0 }.min())
            .environment(\.composerHeightStops, isEnabled ? model : nil)
            .onPreferenceChange(ComposerTextHeightKey.self) { textHeight = $0 }
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { frame in
                barFrame = frame
                model.isEnabled = isEnabled
                model.barFrame = frame
                model.screenSize = UIApplication.shared.connectedScenes
                    .compactMap { ($0 as? UIWindowScene)?.screen.bounds.size }
                    .first ?? .zero
            }
    }

    /// What the text may take of `room`, less the rest of the bar; never under its one line.
    private var roomCap: CGFloat? {
        guard let room, textHeight > 0, barFrame.height > 0 else { return nil }
        return max(room.minimumText, room.height - (barFrame.height - textHeight))
    }

    private var cap: CGFloat? {
        guard isEnabled, model.applies, textHeight > 0 else { return nil }
        return GhosttyComposerHeightStops.textCap(
            screenHeight: model.screenSize.height,
            share: model.stops.capShare(isKeyboardVisible: isKeyboardVisible),
            barBottom: barFrame.maxY,
            chrome: barFrame.height - textHeight
        )
    }
}
