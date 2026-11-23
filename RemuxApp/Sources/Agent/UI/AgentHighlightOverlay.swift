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

    init(
        id: String,
        target: AgentApprovalTarget?,
        style: Style,
        label: String,
        verb: String? = nil,
        animation: AgentHighlightAnimation = .none,
        isTyping: Bool = false,
        session: String? = nil
    ) {
        self.id = id
        self.target = target
        self.style = style
        self.label = label
        self.verb = verb ?? label
        self.animation = animation
        self.isTyping = isTyping
        self.session = session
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

/// The frames the terminal screen offers for highlights, by highlight id, plus the windows button under
/// `AgentHighlightAnchorKey.windowsButton`. Set with `anchorPreference` on the views that draw the target, so
/// the overlay outlines exactly where they are.
struct AgentHighlightAnchorKey: PreferenceKey {
    static let windowsButton = "terminal.windows"

    static let defaultValue: [String: Anchor<CGRect>] = [:]

    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// Outlines each highlight's target in palette 3, with its label in a tag at the outline's top trailing corner.
/// Highlights without an anchor (a target not on screen) draw nothing.
struct AgentHighlightOverlay: View {
    let highlights: [AgentHighlight]
    let anchors: [String: Anchor<CGRect>]

    @Environment(\.remuxAppTheme) private var environmentTheme
    private var theme: TerminalTheme { environmentTheme ?? .ghosttyDefault }

    init(highlights: [AgentHighlight], anchors: [String: Anchor<CGRect>] = [:]) {
        self.highlights = highlights
        self.anchors = anchors
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                ForEach(highlights) { highlight in
                    if let anchor = anchors[highlight.id], !proxy[anchor].intersection(CGRect(origin: .zero, size: proxy.size)).isNull {
                        // Kept on screen, so a grid wider than the viewport still shows its outline's tag.
                        let frame = proxy[anchor].intersection(CGRect(origin: .zero, size: proxy.size))
                        outline(highlight, frame: frame)
                            .padding(.leading, frame.minX)
                            .padding(.top, frame.minY)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .allowsHitTesting(false)
    }

    private func outline(_ highlight: AgentHighlight, frame: CGRect) -> some View {
        let ink = theme.paletteColor(3)
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        return shape
            .strokeBorder(ink, style: StrokeStyle(lineWidth: 1.5, dash: highlight.style == .action ? [4, 3] : []))
            .overlay(alignment: .topTrailing) {
                if frame.height >= 36 {
                    Text(highlight.label)
                        .font(RemuxFont.font(.caption2, weight: .medium))
                        .lineLimit(1)
                        .foregroundStyle(Color(uiColor: AgentCaptionInk.inkOnPalette(3, theme: theme)))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(ink))
                        .padding(3)
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                }
            }
            .frame(width: max(frame.width, 0), height: max(frame.height, 0))
            .accessibilityElement()
            .accessibilityLabel(Text("\(highlight.label)"))
            .accessibilityIdentifier("agent.highlight")
    }
}

/// Offers the frames of the panes, or the whole window, that highlights outline in the terminal's viewport,
/// placed on the viewport's grid by `GhosttyCompositeViewportLayout`, the layout the panes themselves take.
struct AgentHighlightViewportAnchors: View {
    let regions: [String: AgentHighlightRegion]
    let projection: GhosttyTerminalViewportPresentationProjection
    let size: CGSize

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(frames, id: \.id) { item in
                Color.clear
                    .frame(width: item.rect.width, height: item.rect.height)
                    .agentHighlightAnchor(item.id)
                    .padding(.leading, item.rect.minX)
                    .padding(.top, item.rect.minY)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var frames: [(id: String, rect: CGRect)] {
        guard !regions.isEmpty, let grid = projection.windowGrid, let cell = projection.cellMetrics,
              let layout = GhosttyCompositeViewportLayout(bounds: CGRect(origin: .zero, size: size), grid: grid, cellMetrics: cell)
        else { return [] }
        return regions.sorted { $0.key < $1.key }.compactMap { id, region in
            switch region {
            case .pane(let surface):
                guard let cells = projection.panes.first(where: { $0.id == surface })?.visibleFrame else { return nil }
                return (id, layout.frame(for: cells))
            case .shownWindow:
                return (id, CGRect(origin: layout.origin, size: layout.canvasSize))
            case .otherWindow:
                return nil
            }
        }
    }

    /// The frame each highlight outlines: its own, or the windows button for a target in a window not on screen.
    static func anchors(
        for highlights: [AgentHighlight],
        regions: [String: AgentHighlightRegion],
        offered: [String: Anchor<CGRect>]
    ) -> [String: Anchor<CGRect>] {
        var anchors: [String: Anchor<CGRect>] = [:]
        for highlight in highlights {
            let key = regions[highlight.id] == .otherWindow ? AgentHighlightAnchorKey.windowsButton : highlight.id
            anchors[highlight.id] = offered[key]
        }
        return anchors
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
