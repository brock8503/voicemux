import UIKit

/// The pane extent a resize handle changes: a vertical separator moves the left pane's width, a
/// horizontal one the upper pane's height.
enum GhosttyPaneResizeAxis: Equatable, Sendable {
    case width
    case height
}

/// Where the overview's resize handles sit: a pill on the middle of each separator between two panes,
/// with a finger-sized hit area around it.
enum GhosttyPaneResizeHandleLayout {
    static let hitSize: CGFloat = 44
    static let pillLength: CGFloat = 36
    static let pillThickness: CGFloat = 5

    struct Handle: Equatable {
        let separator: GhosttyPaneSeparatorSegment
        let pillFrame: CGRect
        let hitFrame: CGRect

        var axis: GhosttyPaneResizeAxis {
            separator.orientation == .vertical ? .width : .height
        }
    }

    /// The handles for a window shown whole; none for a zoomed window or a single pane.
    static func handles(
        in projection: GhosttyTerminalViewportPresentationProjection,
        origin: CGPoint,
        cellSize: CGSize
    ) -> [Handle] {
        guard projection.isOverview else { return [] }
        return handles(for: projection.paneSeparators, origin: origin, cellSize: cellSize)
    }

    static func handles(
        for separators: [GhosttyPaneSeparatorSegment],
        origin: CGPoint,
        cellSize: CGSize
    ) -> [Handle] {
        separators.map { separator in
            let middle = (separator.start + separator.end) / 2
            let center: CGPoint
            let pillSize: CGSize
            switch separator.orientation {
            case .vertical:
                center = CGPoint(
                    x: origin.x + separator.position * cellSize.width,
                    y: origin.y + middle * cellSize.height
                )
                pillSize = CGSize(width: pillThickness, height: pillLength)
            case .horizontal:
                center = CGPoint(
                    x: origin.x + middle * cellSize.width,
                    y: origin.y + separator.position * cellSize.height
                )
                pillSize = CGSize(width: pillLength, height: pillThickness)
            }
            return Handle(
                separator: separator,
                pillFrame: centered(pillSize, at: center),
                hitFrame: centered(CGSize(width: hitSize, height: hitSize), at: center)
            )
        }
    }

    /// The first pane's new extent after a drag of `dragPoints` along the handle's axis, in whole cells,
    /// leaving the other pane at least one cell beside the border. Nil when the drag changes nothing.
    static func targetCells(
        for separator: GhosttyPaneSeparatorSegment,
        firstPaneFrame: GhosttyTerminalGridRect,
        dragPoints: CGFloat,
        cellSize: CGSize,
        windowExtent: UInt32
    ) -> UInt32? {
        let vertical = separator.orientation == .vertical
        let cell = vertical ? cellSize.width : cellSize.height
        guard cell > 0, windowExtent >= 3 else { return nil }
        let current = Int64(vertical ? firstPaneFrame.columns : firstPaneFrame.rows)
        let moved = current + Int64((dragPoints / cell).rounded())
        let target = min(max(moved, 1), Int64(windowExtent) - 2)
        guard target != current else { return nil }
        return UInt32(target)
    }

    private static func centered(_ size: CGSize, at center: CGPoint) -> CGRect {
        CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
    }
}

/// The overview's resize handles, over the panes. It takes touches only inside a handle's hit area, so
/// every other touch reaches the panes and the window's own gestures.
final class GhosttyPaneResizeHandlesUIView: UIView {
    /// A finished drag: the pane left of or above the separator, the extent it changes, and its new size in cells.
    var onResize: ((UUID, GhosttyPaneResizeAxis, UInt32) -> Void)?

    private var handleViews: [GhosttyPaneResizeHandleView] = []
    private var projection = GhosttyTerminalViewportPresentationProjection.empty
    private var cellSize = CGSize.zero
    private var origin = CGPoint.zero
    private var enabled = false
    private var isDragging: Bool { handleViews.contains { $0.isDragging } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        handleViews.contains { !$0.isHidden && $0.frame.contains(point) }
    }

    /// Lays the handles out for `projection` on a canvas whose cell (0, 0) is at this view's `origin`.
    /// A drag in progress keeps its handle until it ends.
    func update(
        projection: GhosttyTerminalViewportPresentationProjection,
        origin: CGPoint,
        cellSize: CGSize,
        enabled: Bool
    ) {
        self.projection = projection
        self.cellSize = cellSize
        self.origin = origin
        self.enabled = enabled
        guard !isDragging else { return }
        let handles = enabled
            ? GhosttyPaneResizeHandleLayout.handles(in: projection, origin: origin, cellSize: cellSize)
            : []
        while handleViews.count > handles.count {
            handleViews.removeLast().removeFromSuperview()
        }
        while handleViews.count < handles.count {
            let view = GhosttyPaneResizeHandleView()
            view.onEnded = { [weak self] handle, translation in self?.finish(handle, translation: translation) }
            addSubview(view)
            handleViews.append(view)
        }
        for (view, handle) in zip(handleViews, handles) {
            view.place(handle, cellSize: cellSize)
        }
    }

    private func finish(_ handle: GhosttyPaneResizeHandleLayout.Handle, translation: CGFloat) {
        // A layout update that arrived during the drag was held back; lay the handles out for it now.
        defer { update(projection: projection, origin: origin, cellSize: cellSize, enabled: enabled) }
        guard let grid = projection.windowGrid,
              let firstFrame = projection.panes.first(where: { $0.id == handle.separator.firstPaneID })?.visibleFrame,
              let cells = GhosttyPaneResizeHandleLayout.targetCells(
                  for: handle.separator,
                  firstPaneFrame: firstFrame,
                  dragPoints: translation,
                  cellSize: cellSize,
                  windowExtent: handle.axis == .width ? grid.columns : grid.rows
              )
        else { return }
        onResize?(handle.separator.firstPaneID, handle.axis, cells)
    }
}

/// One handle: its hit area, the pill in the middle, and while dragging an accent line where the border
/// will land, snapped to whole cells.
private final class GhosttyPaneResizeHandleView: UIView {
    var onEnded: ((GhosttyPaneResizeHandleLayout.Handle, CGFloat) -> Void)?
    private(set) var isDragging = false

    private let pill = UIView()
    private let preview = UIView()
    private var handle: GhosttyPaneResizeHandleLayout.Handle?
    private var cellSize = CGSize.zero
    private var restingFrame = CGRect.zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false
        preview.isHidden = true
        preview.isUserInteractionEnabled = false
        pill.isUserInteractionEnabled = false
        pill.layer.cornerCurve = .continuous
        addSubview(preview)
        addSubview(pill)
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:))))
        isAccessibilityElement = true
        accessibilityLabel = "Resize pane"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func place(_ handle: GhosttyPaneResizeHandleLayout.Handle, cellSize: CGSize) {
        self.handle = handle
        self.cellSize = cellSize
        restingFrame = handle.hitFrame
        transform = .identity
        frame = handle.hitFrame
        let pillFrame = handle.pillFrame.offsetBy(dx: -handle.hitFrame.minX, dy: -handle.hitFrame.minY)
        pill.frame = pillFrame
        pill.layer.cornerRadius = GhosttyPaneResizeHandleLayout.pillThickness / 2
        pill.backgroundColor = VoiceMuxAccent.uiFill.withAlphaComponent(0.9)
        preview.backgroundColor = VoiceMuxAccent.uiFill
        let length = (handle.separator.end - handle.separator.start)
        switch handle.axis {
        case .width:
            let height = length * cellSize.height
            preview.frame = CGRect(x: bounds.midX - 1, y: bounds.midY - height / 2, width: 2, height: height)
        case .height:
            let width = length * cellSize.width
            preview.frame = CGRect(x: bounds.midX - width / 2, y: bounds.midY - 1, width: width, height: 2)
        }
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        guard let handle else { return }
        let raw = recognizer.translation(in: superview)
        let along = handle.axis == .width ? raw.x : raw.y
        let cell = handle.axis == .width ? cellSize.width : cellSize.height
        let snapped = cell > 0 ? (along / cell).rounded() * cell : 0
        switch recognizer.state {
        case .began, .changed:
            isDragging = true
            preview.isHidden = false
            transform = handle.axis == .width
                ? CGAffineTransform(translationX: snapped, y: 0)
                : CGAffineTransform(translationX: 0, y: snapped)
        case .ended:
            reset()
            onEnded?(handle, along)
        default:
            reset()
        }
    }

    private func reset() {
        isDragging = false
        preview.isHidden = true
        transform = .identity
        frame = restingFrame
    }
}
