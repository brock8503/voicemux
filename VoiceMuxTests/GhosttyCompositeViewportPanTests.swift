import SwiftUI
import UIKit
import XCTest
@testable import VoiceMux

/// The viewport of a terminal wider than the screen, laid out at its full width with the screen's pan: the pan
/// moves the window's canvas without resizing it, and goes back to the left edge when another pane is shown,
/// though not for the first pane a viewport shows (the kept terminal appearing over a reconnect).
@MainActor
final class GhosttyCompositeViewportPanTests: XCTestCase {
    private let size = CGSize(width: 402, height: 726)
    /// 8 x 16 points at 2x: 100 columns are 800 points, just under twice the width.
    private let cell = GhosttyTerminalCellDisplayMetrics(pixelWidth: 16, pixelHeight: 32, contentScale: 2)
    private let grid = GhosttyTerminalGridSize(columns: 100, rows: 40)

    func testAPanMovesTheCanvasWithoutResizingIt() throws {
        let pan = GhosttyTerminalHorizontalPan()
        let (window, host) = show(viewport(focus: UUID(), pan: pan))
        defer { hide(window) }
        let area = try XCTUnwrap(descendant(of: host.view, named: "GhosttyCompositeViewportContainerView"))
        let lines = try XCTUnwrap(descendant(of: area, named: "GhosttyPaneLinesUIView"), "no view of the window's canvas")
        XCTAssertEqual(pan.maxOffset, 800 - size.width, "the range isn't the canvas past the screen")
        XCTAssertEqual(lines.frame, CGRect(x: 0, y: lines.frame.minY, width: 800, height: lines.frame.height))
        let before = lines.frame

        pan.pan(by: -100)
        area.layoutIfNeeded()

        XCTAssertEqual(lines.frame, before.offsetBy(dx: -100, dy: 0), "the canvas didn't move with the pan")
    }

    func testTheFirstPaneShownKeepsThePanAndAnotherResetsIt() {
        let pan = GhosttyTerminalHorizontalPan()
        pan.setRange(maxOffset: 300)
        pan.pan(by: -100)
        let first = UUID()
        let (window, host) = show(viewport(focus: first, pan: pan))
        defer { hide(window) }
        XCTAssertEqual(pan.offset, 100, "the first pane the viewport showed reset the pan")

        host.rootView = viewport(focus: first, pan: pan)
        settle(host)
        XCTAssertEqual(pan.offset, 100, "an update showing the same pane reset the pan")

        host.rootView = viewport(focus: first, pan: pan, isServerZoomed: true)
        settle(host)
        XCTAssertEqual(pan.offset, 100, "zooming the pane shown reset the pan")

        host.rootView = viewport(focus: UUID(), pan: pan)
        settle(host)
        XCTAssertEqual(pan.offset, 0, "showing another pane didn't send the pan to the left edge")
    }

    private func viewport(
        focus: UUID, pan: GhosttyTerminalHorizontalPan, isServerZoomed: Bool = false
    ) -> GhosttyCompositeViewportView {
        let frame = GhosttyTerminalGridRect(x: 0, y: 0, columns: grid.columns, rows: grid.rows)
        let projection = GhosttyTerminalViewportPresentationProjection(
            windowGrid: grid,
            cellMetrics: cell,
            panes: [.init(id: focus, normalFrame: frame, visibleFrame: frame, isFocused: true, currentCommand: "",
                          currentPath: "")],
            paneLines: [],
            focusedSurfaceID: focus,
            isServerZoomed: isServerZoomed,
            windowCount: 1
        )
        return GhosttyCompositeViewportView(
            surfaceLookup: .empty,
            projection: projection,
            terminalTheme: TerminalTheme.allCases[0],
            trackpadDriver: GhosttyKeyboardCursorTrackpadDriver(),
            onSurfaceTap: nil,
            onPreviewSelection: nil,
            onWindowSwipe: nil,
            sendKeyEventToSurface: { _, _ in false },
            isMouseCaptured: { _ in false },
            submitMouseButton: nil,
            submitMousePosition: nil,
            submitMouseScroll: nil,
            selectionSource: nil,
            widthFactor: 2,
            horizontalPan: pan
        )
    }

    private func show<Content: View>(_ content: Content) -> (UIWindow, UIHostingController<Content>) {
        let host = UIHostingController(rootView: content)
        host.safeAreaRegions = []
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        return (window, host)
    }

    private func hide(_ window: UIWindow) {
        window.isHidden = true
        window.rootViewController = nil
    }

    /// SwiftUI hands a new root view to its views on its next update, which here can take a few tenths of a second.
    private func settle(_ host: UIViewController) {
        RunLoop.main.run(until: Date().addingTimeInterval(1))
        host.view.layoutIfNeeded()
    }

    /// The first view under `root`, depth first, whose class is named `name`.
    private func descendant(of root: UIView, named name: String) -> UIView? {
        for view in root.subviews {
            if String(describing: type(of: view)) == name { return view }
            if let found = descendant(of: view, named: name) { return found }
        }
        return nil
    }
}
