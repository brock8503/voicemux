import SwiftUI
import UIKit

/// What a tile in one of the menu's action grids does.
enum TerminalNavigationAction: Hashable {
    case goTo, zoom, unzoom, rename, move, close
    case newWindow, detachOthers
    case splitRight, splitDown, layout
    case preset(TmuxSessionController.LayoutPreset)
}

/// One tile of an action grid: a large icon over a short label, a cell of the grid's table.
struct TerminalNavigationTile: Identifiable, Equatable {
    let action: TerminalNavigationAction
    let title: String
    let systemImage: String
    let identifier: String
    /// Off, the tile stays in its place, dimmed, so the grid keeps its shape.
    var isEnabled = true
    var isDestructive = false
    /// What VoiceOver reads: the title with the thing it acts on, "Close pane", where the tile shows "Close".
    var accessibilityLabel: String

    init(
        action: TerminalNavigationAction, title: String, systemImage: String, identifier: String,
        isEnabled: Bool = true, isDestructive: Bool = false, accessibilityLabel: String? = nil
    ) {
        self.action = action
        self.title = title
        self.systemImage = systemImage
        self.identifier = identifier
        self.isEnabled = isEnabled
        self.isDestructive = isDestructive
        self.accessibilityLabel = accessibilityLabel ?? title
    }

    var id: String { identifier }

    /// How many tiles a row takes: as many 72 point squares, 8 apart and 12 in from the menu's edges, as fit.
    static let size: CGFloat = 72
    static let spacing: CGFloat = 8
    static let inset: CGFloat = 12
    /// The label's inset from the tile's sides.
    static let labelInset: CGFloat = 4
    /// The label shrinks to this much of its size before it truncates.
    static let labelMinimumScale: CGFloat = 0.7
    /// The label grows with the text size up to this, the size at which the longest title still fits one line of
    /// the narrowest tile within `labelMinimumScale`.
    static let maxLabelPointSize: CGFloat = 15
    /// A tile's height at the smallest label sizes.
    static let minimumHeight: CGFloat = 80

    /// A tile's height for a label at `pointSize`: the icon takes the top three quarters, and one line of the label
    /// the bottom quarter.
    static func height(labelPointSize pointSize: CGFloat) -> CGFloat {
        max(minimumHeight, (VoiceMuxFont.uiFixed(pointSize, weight: .medium).lineHeight * 4).rounded(.up))
    }

    /// The width a label has in the narrowest tile: a row of the smallest menu's columns, less the label's insets.
    static var narrowestLabelWidth: CGFloat {
        let menu = TerminalNavigationMenu.width(available: 0)
        return menu / CGFloat(TerminalNavigationGrids.columns(menuWidth: menu)) - 2 * labelInset
    }

    /// The label's size for caption2 at `size`: the text size's, up to `maxLabelPointSize`.
    static func labelPointSize(_ size: CGFloat) -> CGFloat {
        min(size, maxLabelPointSize)
    }
}

/// The contents and the column math of the menu's action grids.
enum TerminalNavigationGrids {
    /// How many tiles a row of a menu `menuWidth` wide takes: 3 on the smallest phone, 4 on a phone held upright,
    /// 5 in landscape at the menu's 420 point cap.
    static func columns(menuWidth: CGFloat) -> Int {
        let tile = TerminalNavigationTile.self
        return max(1, Int((menuWidth - 2 * tile.inset + tile.spacing) / (tile.size + tile.spacing)))
    }

    /// A pane's actions: Go to, Zoom (Unzoom when `isZoomed`), Rename, Move (off without another pane to join,
    /// `canMove`) and Close.
    static func paneTiles(_ pane: TerminalNavigationPane, isZoomed: Bool, canMove: Bool) -> [TerminalNavigationTile] {
        func id(_ name: String) -> String { "terminal.navigation.pane-action.\(name)" }
        let tiles = [
            TerminalNavigationTile(action: .goTo, title: "Go to", systemImage: "arrow.right.to.line", identifier: id("open")),
            isZoomed
                ? TerminalNavigationTile(
                    action: .unzoom, title: "Unzoom", systemImage: "arrow.down.right.and.arrow.up.left", identifier: id("zoom")
                )
                : TerminalNavigationTile(
                    action: .zoom, title: "Zoom", systemImage: "arrow.up.left.and.arrow.down.right", identifier: id("zoom")
                ),
            TerminalNavigationTile(
                action: .rename, title: "Rename", systemImage: "pencil", identifier: id("rename"),
                isEnabled: pane.renameField != nil
            ),
            TerminalNavigationTile(
                action: .move, title: "Move", systemImage: "rectangle.portrait.and.arrow.right", identifier: id("move"),
                isEnabled: canMove
            ),
            TerminalNavigationTile(
                action: .close, title: "Close", systemImage: "xmark", identifier: id("close"), isDestructive: true
            ),
        ]
        return tiles.map { tile in
            var named = tile
            named.accessibilityLabel = "\(tile.title) pane"
            return named
        }
    }
}

extension TerminalNavigationGrids {
    /// A window's actions: Go to, Rename (off without a rename field), Split Right, Split Down, Layout, Move (off
    /// while the window's own number isn't known) and Close.
    static func windowTiles(_ window: TerminalNavigationWindow) -> [TerminalNavigationTile] {
        func id(_ name: String) -> String { "terminal.navigation.window-action.\(name)" }
        return [
            TerminalNavigationTile(
                action: .goTo, title: "Go to", systemImage: "arrow.right.to.line", identifier: id("open"),
                accessibilityLabel: "Go to window"
            ),
            TerminalNavigationTile(
                action: .rename, title: "Rename", systemImage: "pencil", identifier: id("rename"),
                isEnabled: window.renameField != nil, accessibilityLabel: "Rename window"
            ),
            TerminalNavigationTile(
                action: .splitRight, title: "Split Right", systemImage: "rectangle.split.2x1", identifier: id("split-right"),
                accessibilityLabel: "Split window right"
            ),
            TerminalNavigationTile(
                action: .splitDown, title: "Split Down", systemImage: "rectangle.split.1x2", identifier: id("split-down"),
                accessibilityLabel: "Split window down"
            ),
            TerminalNavigationTile(
                action: .layout, title: "Layout", systemImage: "rectangle.3.group", identifier: id("layout"),
                accessibilityLabel: "Window layout"
            ),
            TerminalNavigationTile(
                action: .move, title: "Move", systemImage: "rectangle.portrait.and.arrow.right", identifier: id("move"),
                isEnabled: window.index != nil, accessibilityLabel: "Move window"
            ),
            TerminalNavigationTile(
                action: .close, title: "Close", systemImage: "xmark", identifier: id("close"), isDestructive: true,
                accessibilityLabel: "Close window"
            ),
        ]
    }

    /// A session's actions: Go to, Rename, New Window, Detach Others and Close. The menu reaches only the session
    /// on screen, so another session offers Go to alone, its other tiles in place and off; Detach Others is off too
    /// while no other client is attached to it, or while that isn't known (`otherClients` nil).
    static func sessionTiles(_ session: TerminalNavigationSession, otherClients: Int?) -> [TerminalNavigationTile] {
        func id(_ name: String) -> String { "terminal.navigation.session-action.\(name)" }
        let current = session.isCurrent
        return [
            TerminalNavigationTile(
                action: .goTo, title: "Go to", systemImage: "arrow.right.to.line", identifier: id("open"),
                accessibilityLabel: "Go to session"
            ),
            TerminalNavigationTile(
                action: .rename, title: "Rename", systemImage: "pencil", identifier: id("rename"),
                isEnabled: current, accessibilityLabel: "Rename session"
            ),
            TerminalNavigationTile(
                action: .newWindow, title: "New Window", systemImage: "plus.square", identifier: id("new-window"),
                isEnabled: current, accessibilityLabel: "New window"
            ),
            TerminalNavigationTile(
                action: .detachOthers, title: "Detach Others", systemImage: "rectangle.portrait.and.arrow.right",
                identifier: id("detach-others"), isEnabled: current && (otherClients ?? 0) > 0,
                accessibilityLabel: "Detach other clients"
            ),
            TerminalNavigationTile(
                action: .close, title: "Close", systemImage: "xmark", identifier: id("close"),
                isEnabled: current, isDestructive: true, accessibilityLabel: "Close session"
            ),
        ]
    }

    /// tmux's five layouts, in `select-layout`'s order, each named for what it does to the panes.
    static let layoutTiles: [TerminalNavigationTile] = TmuxSessionController.LayoutPreset.allCases.map { preset in
        let (title, systemImage): (String, String) = switch preset {
        case .evenHorizontal: ("Even Across", "rectangle.split.3x1")
        case .evenVertical: ("Even Down", "rectangle.grid.1x2")
        case .mainHorizontal: ("Main Top", "rectangle.tophalf.inset.filled")
        case .mainVertical: ("Main Left", "rectangle.lefthalf.inset.filled")
        case .tiled: ("Tiled", "rectangle.split.2x2")
        }
        return TerminalNavigationTile(
            action: .preset(preset), title: title, systemImage: systemImage,
            identifier: "terminal.navigation.layout.\(preset.rawValue)"
        )
    }
}

/// An action grid, drawn as a table: as many tiles a row as the menu's width fits, each row the menu's full width,
/// with the list's hairline between tiles across and down and under the title; a short last row keeps the columns.
struct TerminalNavigationTileGrid: View {
    let tiles: [TerminalNavigationTile]
    let menuWidth: CGFloat
    let perform: (TerminalNavigationAction) -> Void

    var body: some View {
        let count = min(TerminalNavigationGrids.columns(menuWidth: menuWidth), max(tiles.count, 1))
        let rows = stride(from: 0, to: tiles.count, by: count).map { Array(tiles[$0..<min($0 + count, tiles.count)]) }
        VStack(spacing: 0) {
            TerminalNavigationGridLine(axis: .horizontal)
            ForEach(rows.indices, id: \.self) { row in
                if row > 0 { TerminalNavigationGridLine(axis: .horizontal) }
                HStack(spacing: 0) {
                    ForEach(Array(rows[row].enumerated()), id: \.element.id) { column, tile in
                        if column > 0 { TerminalNavigationGridLine(axis: .vertical) }
                        TerminalNavigationTileView(tile: tile) { perform(tile.action) }
                    }
                    if rows[row].count < count {
                        TerminalNavigationGridLine(axis: .vertical)
                        ForEach(rows[row].count..<count, id: \.self) { _ in
                            Color.clear.frame(maxWidth: .infinity)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The list's row separator, across or down.
private struct TerminalNavigationGridLine: View {
    enum Axis { case horizontal, vertical }
    let axis: Axis

    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(width: axis == .vertical ? 0.5 : nil, height: axis == .horizontal ? 0.5 : nil)
    }
}

private struct TerminalNavigationTileView: View {
    let tile: TerminalNavigationTile
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// caption2 at the text size, as `VoiceMuxFont` sets it, held to the size a tile's label fits at.
    private var labelSize: CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        return TerminalNavigationTile.labelPointSize(VoiceMuxFont.uiFont(.caption2, compatibleWith: traits).pointSize)
    }

    private var tileHeight: CGFloat {
        TerminalNavigationTile.height(labelPointSize: labelSize)
    }

    /// The accent, red for a destructive tile; a tile that can't act wears the theme's placeholder ink, as an empty
    /// field's hint does: the accent faded to 45% all but vanished in Latte (1.3:1).
    private var ink: AnyShapeStyle {
        if !tile.isEnabled { return AnyShapeStyle(VoiceMuxAppPalette.placeholder) }
        return tile.isDestructive ? AnyShapeStyle(Color.red) : AnyShapeStyle(.tint)
    }

    var body: some View {
        Button(action: action) {
            // The icon centred in the top three quarters, the label in the bottom quarter.
            VStack(spacing: 0) {
                Image(systemName: tile.systemImage)
                    .font(.system(size: 22, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: tileHeight * 0.75)
                Text(tile.title)
                    .font(VoiceMuxFont.fixed(labelSize, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(TerminalNavigationTile.labelMinimumScale)
                    .padding(.horizontal, TerminalNavigationTile.labelInset)
                    .frame(maxWidth: .infinity)
                    .frame(height: tileHeight * 0.25, alignment: .top)
            }
            .foregroundStyle(ink)
            .frame(maxWidth: .infinity)
            .frame(height: tileHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!tile.isEnabled)
        .accessibilityLabel(tile.accessibilityLabel)
        .accessibilityIdentifier(tile.identifier)
        // The label stops growing at the accessibility text sizes; a long press shows it large, as a tab bar's do.
        .accessibilityShowsLargeContentViewer {
            Label(tile.title, systemImage: tile.systemImage)
        }
    }
}
