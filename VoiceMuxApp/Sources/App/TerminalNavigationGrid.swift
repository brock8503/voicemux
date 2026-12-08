import SwiftUI
import UIKit

/// What a tile in one of the menu's action grids does.
enum TerminalNavigationAction: Hashable {
    case goTo, zoom, unzoom, rename, move, close
    case newWindow, detachOthers
    case splitRight, splitDown, layout
    case preset(TmuxSessionController.LayoutPreset)
}

/// One tile of an action grid: a large icon over a short label, 72 points square.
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

    static let size: CGFloat = 72
    static let spacing: CGFloat = 8
    /// The grid's inset from the menu's edges.
    static let inset: CGFloat = 12
    static let maxLines = 2
    /// The label's inset from the tile's sides, and the width it wraps in.
    static let labelInset: CGFloat = 4
    static var labelWidth: CGFloat { size - 2 * labelInset }
    /// The label grows with the text size up to this, the size at which the longest word still fits on one line of
    /// a 72 point tile; past it the label would break words or spill out of the tile.
    static let maxLabelPointSize: CGFloat = 17

    /// The height of `maxLines` lines of the label's font at `pointSize`, which every tile's label takes so the
    /// icons above share a line.
    static func labelHeight(pointSize: CGFloat) -> CGFloat {
        (VoiceMuxFont.uiFixed(pointSize, weight: .medium).lineHeight * CGFloat(maxLines)).rounded(.up)
    }

    /// The label's size for caption2 at `size`: the text size's, up to `maxLabelPointSize`.
    static func labelPointSize(_ size: CGFloat) -> CGFloat {
        min(size, maxLabelPointSize)
    }
}

/// The contents and the column math of the menu's action grids.
enum TerminalNavigationGrids {
    /// How many 72 point tiles fit a row of a menu `menuWidth` wide: 3 on the smallest phone, 4 on a phone held
    /// upright, 5 in landscape at the menu's 420 point cap.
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

/// An action grid: as many tiles a row as the menu's width fits, the grid centred and a short last row left-aligned
/// under it.
struct TerminalNavigationTileGrid: View {
    let tiles: [TerminalNavigationTile]
    let menuWidth: CGFloat
    let perform: (TerminalNavigationAction) -> Void

    var body: some View {
        let count = min(TerminalNavigationGrids.columns(menuWidth: menuWidth), max(tiles.count, 1))
        let columns = Array(
            repeating: GridItem(.fixed(TerminalNavigationTile.size), spacing: TerminalNavigationTile.spacing),
            count: count
        )
        LazyVGrid(columns: columns, alignment: .leading, spacing: TerminalNavigationTile.spacing) {
            ForEach(tiles) { tile in
                TerminalNavigationTileView(tile: tile) { perform(tile.action) }
            }
        }
        .frame(width: CGFloat(count) * TerminalNavigationTile.size + CGFloat(count - 1) * TerminalNavigationTile.spacing)
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
        .padding(.bottom, TerminalNavigationTile.inset)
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

    /// The label's height: `maxLines` lines of its font.
    private var labelHeight: CGFloat {
        TerminalNavigationTile.labelHeight(pointSize: labelSize)
    }

    /// The accent, red for a destructive tile; a tile that can't act wears the theme's placeholder ink, as an empty
    /// field's hint does: the accent faded to 45% all but vanished in Latte (1.3:1).
    private var ink: AnyShapeStyle {
        if !tile.isEnabled { return AnyShapeStyle(VoiceMuxAppPalette.placeholder) }
        return tile.isDestructive ? AnyShapeStyle(Color.red) : AnyShapeStyle(.tint)
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: tile.systemImage)
                    .font(.system(size: 22, weight: .semibold))
                    .frame(height: 24)
                Text(tile.title)
                    .font(VoiceMuxFont.fixed(labelSize, weight: .medium))
                    .lineLimit(TerminalNavigationTile.maxLines)
                    .minimumScaleFactor(0.7)
                    .multilineTextAlignment(.center)
                    // Two lines tall whatever the title, from the top, so a one-line title's icon sits level with a
                    // two-line title's ("Detach Others").
                    .frame(width: TerminalNavigationTile.labelWidth, height: labelHeight, alignment: .top)
            }
            .foregroundStyle(ink)
            .frame(width: TerminalNavigationTile.size, height: TerminalNavigationTile.size)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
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
