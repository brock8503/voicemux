import SwiftUI

/// Something the agent is about to act on, or acting on now, outlined in the terminal behind the drawer.
///
/// Two sources feed these, merged by `AgentHighlightModel`: the request under review in
/// `AgentApprovalCoordinator` (`approvals(...)`, style `.approval`) and the tool calls running or just run
/// (`.action`). The overlay is driven only by an array of these. Ids are namespaced by source
/// (`approval:<call id>`, `action:<call id>`), so an approval and an action for the same call never collide.
struct AgentHighlight: Equatable, Identifiable {
    enum Style: Equatable { case approval, action }

    static let approvalLabel = "needs approval"

    let id: String
    /// What is outlined. Nil for an action on a session as a whole (`new_window`, `tmux`), which outlines no
    /// pane or window of its own.
    let target: AgentApprovalTarget?
    let style: Style
    let label: String
    /// The word the terminal labels the target with: the action's verb, or `approvalLabel`.
    let verb: String
    let animation: AgentHighlightAnimation
    /// Whether the agent is typing into the target (`type_text`, `send_keys`).
    let isTyping: Bool
    /// The session an action acts in. Nil for an approval, which is only ever highlighted in its own session.
    let session: String?
    /// For an action on a window: what its tab is known by (`AgentHighlightModel.windowKey`), its index as
    /// tmux shows it. Nil for other targets and for approvals.
    let windowKey: String?

    init(
        id: String,
        target: AgentApprovalTarget?,
        style: Style,
        label: String,
        verb: String? = nil,
        animation: AgentHighlightAnimation = .none,
        isTyping: Bool = false,
        session: String? = nil,
        windowKey: String? = nil
    ) {
        self.id = id
        self.target = target
        self.style = style
        self.label = label
        self.verb = verb ?? label
        self.animation = animation
        self.isTyping = isTyping
        self.session = session
        self.windowKey = windowKey
    }

    static func approvalID(_ callID: String) -> String { "approval:\(callID)" }
    static func actionID(_ callID: String) -> String { "action:\(callID)" }

    /// The approval highlight: the target of `request`, the request under review
    /// (`AgentApprovalCoordinator.reviewRequest`), when it may run in the session on screen (`shownScope`, nil
    /// on Home). A request pinned to another session would be refused there, so nothing in this one is
    /// outlined for it. The highlight's id is `approvalID(request.id)`.
    static func approvals(request: AgentApprovalRequest?, shownScope: AgentApprovalScope?) -> [AgentHighlight] {
        guard let request, let target = request.target else { return [] }
        if let scope = request.scope, scope != shownScope { return [] }
        guard shownScope != nil else { return [] }
        return [AgentHighlight(id: approvalID(request.id), target: target, style: .approval, label: approvalLabel)]
    }
}

/// How a highlight's target moves when it appears: structural changes animate.
enum AgentHighlightAnimation: Equatable {
    case none
    /// The window's tab pulses: a window focused, made or renamed.
    case tabPulse
    /// The pane's outline flashes: a pane split or zoomed.
    case paneFlash
}

/// Where the terminal on screen shows a highlight's target.
enum AgentHighlightRegion: Equatable {
    /// A pane on screen, by its surface id in the viewport projection.
    case pane(UUID)
    /// The window on screen, all of it.
    case shownWindow
    /// A window, or a pane in one, that isn't on screen: its tab is the windows button.
    case otherWindow
}

/// The frames the terminal screen offers for approval outlines that aren't a pane: the window on screen,
/// under `shownWindow`, and the windows button, the tab of every window not on screen, under `windowsButton`.
/// Set with `anchorPreference` on the views that draw the target, so the overlay outlines exactly where they
/// are. Panes and window tabs have their own keys (`AgentPaneFramePreferenceKey`,
/// `AgentWindowFramePreferenceKey`).
struct AgentHighlightAnchorKey: PreferenceKey {
    static let windowsButton = "terminal.windows"
    static let shownWindow = "terminal.shown-window"

    static let defaultValue: [String: Anchor<CGRect>] = [:]

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// One outline on the terminal. Highlights on the same place draw one outline between them: an approval
/// over any action, else the action that started last, whose verb the chip shows.
struct AgentOutline: Equatable, Identifiable {
    enum Place: Hashable {
        /// A pane on screen, by tmux id (`%4`).
        case pane(String)
        /// The window on screen, all of it: an approval for the window itself, or an action on it.
        case shownWindow
        /// The windows button: the tab of every window not on screen, for an approval there; and the tab of the
        /// window an action acts on while the terminal can't place that window.
        case windowTab
    }

    let place: Place
    let highlight: AgentHighlight

    var id: Place { place }

    /// The outlines `highlights` draw, in the order their places first come. `regions` places highlights by id, as
    /// the terminal resolves them (`agentHighlightRegion(for:)`). An action's own target places it, but one on the
    /// window on screen outlines all of it, as an approval does (the user, 2026-12-17). One on nothing draws nothing.
    static func outlines(for highlights: [AgentHighlight], regions: [String: AgentHighlightRegion]) -> [AgentOutline] {
        var order: [Place] = []
        var chosen: [Place: AgentHighlight] = [:]
        for highlight in highlights {
            guard let place = place(of: highlight, region: regions[highlight.id]) else { continue }
            if let current = chosen[place] {
                // An approval keeps its place; a later action takes another action's.
                guard current.style != .approval else { continue }
            } else {
                order.append(place)
            }
            chosen[place] = highlight
        }
        return order.compactMap { place in chosen[place].map { AgentOutline(place: place, highlight: $0) } }
    }

    private static func place(of highlight: AgentHighlight, region: AgentHighlightRegion?) -> Place? {
        switch highlight.style {
        case .approval:
            switch region {
            case .pane:
                guard case .pane(let id) = highlight.target else { return nil }
                return .pane(id)
            case .shownWindow: return .shownWindow
            case .otherWindow: return .windowTab
            case nil: return nil
            }
        case .action:
            switch highlight.target {
            case .pane(let id): return .pane(id)
            case .window: return region == .shownWindow ? .shownWindow : .windowTab
            case nil: return nil
            }
        }
    }

    /// The frame this outline takes, from what the terminal offers; nil when its target isn't on screen.
    func anchor(
        panes: [String: Anchor<CGRect>],
        windows: [String: Anchor<CGRect>],
        others: [String: Anchor<CGRect>]
    ) -> Anchor<CGRect>? {
        switch place {
        case .pane(let id): panes[id]
        case .shownWindow: others[AgentHighlightAnchorKey.shownWindow]
        case .windowTab:
            // An action outlines its own window's tab, which is only on screen while the window is shown.
            highlight.style == .approval
                ? others[AgentHighlightAnchorKey.windowsButton]
                : highlight.windowKey.flatMap { windows[$0] }
        }
    }

    /// What UI tests and VoiceOver find the outline by: plan 08's `agent.highlight` for an approval, else
    /// `agent.highlight.pane.<id>` or `agent.highlight.window.<index>`.
    var accessibilityIdentifier: String {
        guard highlight.style == .action else { return "agent.highlight" }
        switch place {
        case .pane(let id): return "agent.highlight.pane.\(id)"
        case .shownWindow, .windowTab: return "agent.highlight.window.\(highlight.windowKey ?? "")"
        }
    }
}

/// Draws the agent's outlines over the terminal: an approval in palette 3, an action in palette 6. The line of an
/// outline on a pane or on the window on screen is drawn on the viewport (`AgentApprovalOutlineStroke`), out to
/// the screen's edges; only one on a window's tab is boxed here. Each carries its label in a chip at its top
/// trailing corner, and the pane the agent types into shows the typing indicator at its top leading corner, clear
/// of the dock and keys over the terminal's foot. A tab or a window's chip pulses and a new or zoomed pane's chip
/// flashes when they appear, except under Reduce Motion. A target without a frame on screen draws nothing.
struct AgentHighlightOverlay: View {
    let outlines: [AgentOutline]
    /// The frame of each pane the agent types into.
    let typingPanes: [Anchor<CGRect>]
    let anchors: (AgentOutline) -> Anchor<CGRect>?

    init(
        outlines: [AgentOutline],
        typingPanes: [Anchor<CGRect>] = [],
        anchors: @escaping (AgentOutline) -> Anchor<CGRect>?
    ) {
        self.outlines = outlines
        self.typingPanes = typingPanes
        self.anchors = anchors
    }

    @Environment(AgentDrawerEdge.self) private var drawerEdge: AgentDrawerEdge?

    /// The part of `size` above the drawer, when the drawer's sheet starts at global `drawerTop` inside it.
    static func visibleBounds(size: CGSize, globalMinY: CGFloat, drawerTop: CGFloat?) -> CGRect {
        guard let drawerTop else { return CGRect(origin: .zero, size: size) }
        let height = min(size.height, max(drawerTop - globalMinY, 0))
        return CGRect(x: 0, y: 0, width: size.width, height: height)
    }

    /// Where an outline of `target` is drawn: within `visible`, the part above the drawer, kept on screen so a
    /// grid wider than the viewport still shows its chip. A target the drawer covers completely is still
    /// outlined, within `full`, so what the agent acts on is never left unmarked.
    static func shownFrame(_ target: CGRect, visible: CGRect, full: CGRect) -> CGRect? {
        let above = target.intersection(visible)
        if !above.isEmpty { return above }
        let onScreen = target.intersection(full)
        return onScreen.isNull ? nil : onScreen
    }

    var body: some View {
        GeometryReader { proxy in
            let bounds = Self.visibleBounds(
                size: proxy.size, globalMinY: proxy.frame(in: .global).minY, drawerTop: drawerEdge?.top
            )
            ZStack(alignment: .topLeading) {
                ForEach(outlines) { outline in
                    if let anchor = anchors(outline),
                       let frame = Self.shownFrame(proxy[anchor], visible: bounds, full: CGRect(origin: .zero, size: proxy.size)) {
                        AgentOutlineView(outline: outline, size: frame.size)
                            .padding(.leading, frame.minX)
                            .padding(.top, frame.minY)
                    }
                }
                ForEach(Array(typingPanes.enumerated()), id: \.offset) { _, anchor in
                    let frame = proxy[anchor].intersection(bounds)
                    if !frame.isNull, frame.height >= 36 {
                        AgentTypingIndicator()
                            .padding(5)
                            .frame(width: frame.width, height: frame.height, alignment: .topLeading)
                            .padding(.leading, frame.minX)
                            .padding(.top, frame.minY)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .allowsHitTesting(false)
    }
}

/// One outline, its chip, and its pulse or flash.
private struct AgentOutlineView: View {
    let outline: AgentOutline
    let size: CGSize

    @Environment(\.voicemuxAppTheme) private var environmentTheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scale: CGFloat = 1
    @State private var opacity: Double = 1

    private var theme: TerminalTheme { environmentTheme ?? TerminalSettings.default.theme }
    private var highlight: AgentHighlight { outline.highlight }
    private var isApproval: Bool { highlight.style == .approval }
    private var ink: Color { theme.paletteColor(AgentHighlight.paletteIndex(highlight.style)) }
    private var chipInk: Color {
        Color(uiColor: AgentCaptionInk.inkOnPalette(AgentHighlight.paletteIndex(highlight.style), theme: theme))
    }

    /// The tab is shorter than a chip inside it would leave room for, so its chip sits on top of it.
    private var chipSitsAbove: Bool { outline.place == .windowTab || size.height < 36 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        let onViewport = outline.drawsLineOnViewport
        shape.strokeBorder(onViewport ? .clear : ink, lineWidth: 1.5)
            .opacity(onViewport ? 1 : opacity)
            .overlay(alignment: .topTrailing) {
                // Read here, on the main actor: the alignment closures may run off it.
                let above = chipSitsAbove
                chip
                    .scaleEffect(onViewport ? scale : 1, anchor: .topTrailing)
                    .opacity(onViewport ? opacity : 1)
                    .alignmentGuide(.top) { above ? $0[.bottom] + 2 : $0[.top] - 3 }
                    .alignmentGuide(.trailing) { $0[.trailing] + (above ? 0 : 3) }
            }
            .frame(width: max(size.width, 0), height: max(size.height, 0))
            .scaleEffect(onViewport ? 1 : scale)
            .contentShape(.accessibility, Rectangle()) // The whole place, also for a clear line.
        .accessibilityElement()
        .accessibilityLabel(Text(isApproval ? highlight.label : "Agent"))
        .accessibilityValue(Text(highlight.verb))
        .accessibilityIdentifier(outline.accessibilityIdentifier)
        // A new action on the same place animates again.
        .task(id: highlight.id) { await animate() }
    }

    private var chip: some View {
        Text(highlight.label)
            .font(VoiceMuxFont.font(.caption2, weight: .medium))
            .lineLimit(1).minimumScaleFactor(0.5)
            .foregroundStyle(chipInk)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(ink))
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .agentChipWidth(outline, in: size)
    }

    /// A tab pulses 1.0 to 1.06 and back over 0.35 s; a pane flashes twice. Reduce Motion keeps both steady.
    private func animate() async {
        guard !reduceMotion else { return }
        switch highlight.animation {
        case .none:
            break
        case .tabPulse:
            withAnimation(.easeOut(duration: 0.175)) { scale = 1.06 }
            try? await Task.sleep(for: .milliseconds(175))
            withAnimation(.easeIn(duration: 0.175)) { scale = 1 }
        case .paneFlash:
            for _ in 0..<2 {
                withAnimation(.easeInOut(duration: 0.15)) { opacity = 0.15 }
                try? await Task.sleep(for: .milliseconds(150))
                withAnimation(.easeInOut(duration: 0.15)) { opacity = 1 }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }
}

/// Offers the frames of the panes the agent's highlights outline, by tmux pane id, and of the whole window on
/// screen, placed on the viewport's grid by `GhosttyCompositeViewportLayout`, the layout the panes themselves
/// take (`GhosttySingleViewportView` places each pane's UIKit view with the same `frame(for:)`).
struct AgentHighlightViewportAnchors: View {
    /// The surface of each pane to offer, by tmux pane id.
    let panes: [String: UUID]
    let offersShownWindow: Bool
    let projection: GhosttyTerminalViewportPresentationProjection
    let size: CGSize
    /// The width setting's factor and the pan, as the panes take them, so frames move with a wide terminal's panes.
    var widthFactor: CGFloat = 1
    var horizontalPan: GhosttyTerminalHorizontalPan?

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let layout {
                AgentApprovalOutlineStroke(anchors: self, layout: layout)
                ForEach(paneFrames(layout), id: \.id) { item in
                    Color.clear
                        .frame(width: item.rect.width, height: item.rect.height)
                        .agentPaneFrame(item.id)
                        .padding(.leading, item.rect.minX)
                        .padding(.top, item.rect.minY)
                }
                if offersShownWindow {
                    Color.clear
                        .frame(width: layout.canvasSize.width, height: layout.canvasSize.height)
                        .agentHighlightAnchor(AgentHighlightAnchorKey.shownWindow)
                        .padding(.leading, layout.origin.x)
                        .padding(.top, layout.origin.y)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Read only while there is something to offer, so the pan redraws this view only then.
    private var layout: GhosttyCompositeViewportLayout? {
        guard !panes.isEmpty || offersShownWindow else { return nil }
        return Self.layout(
            projection: projection, size: size, widthFactor: widthFactor, panOffset: horizontalPan?.offset ?? 0
        )
    }

    private func paneFrames(_ layout: GhosttyCompositeViewportLayout) -> [(id: String, rect: CGRect)] {
        Self.paneFrames(panes: panes, projection: projection, size: size, layout: layout)
    }

    /// The panes' layout on a viewport `size` big, at the terminal width `widthFactor`, panned `panOffset`.
    static func layout(
        projection: GhosttyTerminalViewportPresentationProjection, size: CGSize, widthFactor: CGFloat,
        panOffset: CGFloat
    ) -> GhosttyCompositeViewportLayout? {
        guard let grid = projection.windowGrid, let cell = projection.cellMetrics else { return nil }
        return GhosttyCompositeViewportLayout(
            bounds: CGRect(origin: .zero, size: size), grid: grid, cellMetrics: cell,
            gridShift: TerminalTopOverscan.gridShift(
                cellHeight: CGFloat(cell.pixelHeight) / CGFloat(cell.contentScale), scale: CGFloat(cell.contentScale)
            ),
            widthFactor: widthFactor,
            panOffset: panOffset
        )?.fitted
    }

    /// A pane with no visible frame (closed, or hidden behind a zoomed one) offers none. A frame is cut to the
    /// viewport: the grid's last row can run past it, under the dock and keys, which an outline mustn't cross,
    /// and a wide terminal's panes run past its sides.
    static func paneFrames(
        panes: [String: UUID], projection: GhosttyTerminalViewportPresentationProjection, size: CGSize,
        layout: GhosttyCompositeViewportLayout
    ) -> [(id: String, rect: CGRect)] {
        let viewport = CGRect(origin: .zero, size: size)
        return panes.sorted { $0.key < $1.key }.compactMap { id, surface in
            guard let cells = projection.panes.first(where: { $0.id == surface })?.visibleFrame else { return nil }
            let rect = layout.frame(for: cells).intersection(viewport)
            return rect.isNull || rect.isEmpty ? nil : (id, rect)
        }
    }
}

private struct AgentHighlightsKey: EnvironmentKey {
    static let defaultValue: [AgentHighlight] = []
}

extension EnvironmentValues {
    /// What the terminal on screen outlines for the agent.
    var agentHighlights: [AgentHighlight] {
        get { self[AgentHighlightsKey.self] }
        set { self[AgentHighlightsKey.self] = newValue }
    }
}

extension View {
    /// Offers this view's bounds as the frame of highlight `id`.
    func agentHighlightAnchor(_ id: String) -> some View {
        anchorPreference(key: AgentHighlightAnchorKey.self, value: .bounds) { [id: $0] }
    }
}
