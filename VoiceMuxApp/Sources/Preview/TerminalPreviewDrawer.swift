import SwiftUI
import UIKit

/// The drawer every preview opens in, whatever it shows (a printed path or address, a picture in the terminal, a
/// composer attachment): the chat drawer's sheet, floating at half height with the terminal above it still in
/// use, or at full height; a drag moves it between them and down from half height closes it. Its header is
/// [leading action] title and subtitle [trailing action], with the content below. Only the top bar moves it: a
/// touch in the content is the content's (a page's scroll or its own drawer, a picture's pan and zoom).
struct TerminalPreviewDrawer<Leading: View, Trailing: View, Content: View>: View {
    let title: String
    let subtitle: String?
    let titleIdentifier: String
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                leading()
                    .frame(width: TerminalPreviewDrawerButtonStyle.size, height: TerminalPreviewDrawerButtonStyle.size)
                VStack(spacing: 1) {
                    Text(title)
                        .font(VoiceMuxFont.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let subtitle {
                        Text(subtitle)
                            .font(VoiceMuxFont.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(titleIdentifier)
                trailing()
                    .frame(width: TerminalPreviewDrawerButtonStyle.size, height: TerminalPreviewDrawerButtonStyle.size)
            }
            .padding(.horizontal, 14)
            .padding(.top, 16)
            .padding(.bottom, 10)
            TerminalPreviewDrawerHairline(style: .separator)
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .terminalPreviewDrawerTouches(.content)
        }
    }
}

/// A line one pixel high across the drawer: along its top edge and under its header.
struct TerminalPreviewDrawerHairline<Style: ShapeStyle>: View {
    let style: Style
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle()
            .fill(style)
            .frame(height: 1 / max(displayScale, 1))
            .accessibilityHidden(true)
    }
}

/// A round header button: Liquid Glass on iOS 26, a material before it. Every drawer's buttons are this one, so
/// they match: a 36 pt circle, its symbol at 17 pt medium in the middle of it.
struct TerminalPreviewDrawerButtonStyle: ViewModifier {
    static let size: CGFloat = 36
    static let symbolSize: CGFloat = 17

    func body(content: Content) -> some View {
        let label = content
            .font(.system(size: Self.symbolSize, weight: .medium))
            .imageScale(.medium)
            .foregroundStyle(.primary)
            .frame(width: Self.size, height: Self.size, alignment: .center)
            .contentShape(Circle())
        if #available(iOS 26.0, *) {
            label.glassEffect(.regular.interactive(), in: Circle())
        } else {
            label.background(.thinMaterial, in: Circle())
        }
    }
}

extension View {
    func terminalPreviewDrawerButton() -> some View {
        modifier(TerminalPreviewDrawerButtonStyle())
    }

    /// The drawer's sheet: the chat drawer's detents and grabber, on a surface raised off the terminal (the
    /// theme's drawer surface, a hairline along its top edge) so what it shows doesn't read as more terminal.
    func terminalPreviewDrawerPresentation(
        _ theme: TerminalTheme,
        detent: Binding<PresentationDetent>
    ) -> some View {
        presentationDetents([.medium, .large], selection: detent)
            .presentationDragIndicator(.visible)
            // A page that scrolls scrolls, at half height too, rather than growing the drawer first.
            .presentationContentInteraction(.scrolls)
            .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            .presentationBackground {
                theme.drawerSurface
                    .overlay(alignment: .top) {
                        TerminalPreviewDrawerHairline(style: theme.drawerHairline)
                    }
            }
            .ghosttyTerminalChromePresentation(theme)
    }
}

/// Which part of the preview drawer a touch starts in: its content, whose touches are its own, or a bar inside the
/// content (a web page's address bar) that moves the drawer as its header does.
enum TerminalPreviewDrawerTouchRegion {
    case content
    case bar
}

extension View {
    /// Marks this view's frame as `region` of the preview drawer it is in.
    func terminalPreviewDrawerTouches(_ region: TerminalPreviewDrawerTouchRegion) -> some View {
        background(TerminalPreviewDrawerTouchMarker(region: region))
    }
}

/// A view no touch lands on, the size of the view it is behind, that tells its drawer's gate where it is.
private struct TerminalPreviewDrawerTouchMarker: UIViewRepresentable {
    let region: TerminalPreviewDrawerTouchRegion

    func makeUIView(context: Context) -> MarkerView {
        let view = MarkerView()
        view.region = region
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: MarkerView, context: Context) {
        view.region = region
    }

    final class MarkerView: UIView {
        var region: TerminalPreviewDrawerTouchRegion = .content

        override func didMoveToWindow() {
            super.didMoveToWindow()
            TerminalPreviewDrawerTouchGate.register(self)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // The sheet's own recognizers may arrive after the marker does, as the sheet finishes presenting.
            TerminalPreviewDrawerTouchGate.register(self)
        }
    }
}

/// Keeps a drag that starts in the drawer's content the content's. The sheet moves two ways: by its own pans, on
/// the views it holds the content in, and by following the content's scroll view, which pulled past its top or
/// bottom pulls the sheet with it. The gate is a pan that takes every drag starting in the content (and none starting
/// in the top bar or a bar marked in the content) along with everything else there, and the sheet's pans wait for
/// it to fail. A drag down over a scroll view already at its top, or up over one at its bottom, stops that scroll
/// view scrolling until the finger lifts, decided on the finger's first move before the scroll may start, so there
/// is no scroll for the sheet to follow; the page still has the touches.
@MainActor
private final class TerminalPreviewDrawerTouchGate: NSObject, UIGestureRecognizerDelegate {
    private static var key: UInt8 = 0

    private let recognizer = GateRecognizer()
    private let firstMove = FirstMoveRecognizer()
    private var markers: [WeakMarker] = []
    private var gatedRecognizers = Set<ObjectIdentifier>()

    private struct WeakMarker {
        weak var view: TerminalPreviewDrawerTouchMarker.MarkerView?
    }

    static func register(_ marker: TerminalPreviewDrawerTouchMarker.MarkerView) {
        guard marker.window != nil, let sheetView = presentedSheetView(of: marker) else { return }
        let gate = objc_getAssociatedObject(sheetView, &key) as? TerminalPreviewDrawerTouchGate ?? {
            let gate = TerminalPreviewDrawerTouchGate()
            sheetView.addGestureRecognizer(gate.recognizer)
            sheetView.addGestureRecognizer(gate.firstMove)
            objc_setAssociatedObject(sheetView, &key, gate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            return gate
        }()
        gate.add(marker)
        gate.gateSheetPans(above: sheetView)
    }

    override init() {
        super.init()
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.delegate = self
        firstMove.gate = recognizer
        firstMove.cancelsTouchesInView = false
        firstMove.delaysTouchesBegan = false
        firstMove.delaysTouchesEnded = false
        firstMove.delegate = self
    }

    /// The view of the sheet the marker is in: the presented controller's, under the sheet's own views.
    private static func presentedSheetView(of marker: UIView) -> UIView? {
        var responder: UIResponder? = marker
        while let next = responder {
            if let controller = next as? UIViewController, controller.parent == nil,
               controller.presentingViewController != nil {
                return controller.view
            }
            responder = next.next
        }
        return nil
    }

    private func add(_ marker: TerminalPreviewDrawerTouchMarker.MarkerView) {
        markers.removeAll { $0.view == nil }
        guard !markers.contains(where: { $0.view === marker }) else { return }
        markers.append(WeakMarker(view: marker))
    }

    /// The sheet's pans, on the views it holds the content in, wait for the gate. The system's own gestures (the
    /// home indicator's) don't.
    private func gateSheetPans(above sheetView: UIView) {
        var view = sheetView.superview
        while let current = view {
            for case let pan as UIPanGestureRecognizer in current.gestureRecognizers ?? []
            where gatedRecognizers.insert(ObjectIdentifier(pan)).inserted {
                pan.require(toFail: recognizer)
            }
            view = current.superview
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        func contains(_ region: TerminalPreviewDrawerTouchRegion) -> Bool {
            markers.contains { marker in
                guard let view = marker.view, view.window != nil, view.region == region else { return false }
                return view.bounds.contains(touch.location(in: view))
            }
        }
        guard contains(.content) && !contains(.bar) else { return false }
        // A touch's view is gone by the time the recognizers see it move.
        recognizer.touchedView = touch.view
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    /// The gate's pan. A scroll view it stopped scrolls again once the finger lifts.
    private final class GateRecognizer: UIPanGestureRecognizer {
        weak var touchedView: UIView?
        var stopped: [UIScrollView] = []

        /// Past the first move, a drag that reaches a scroll view's edge while pulling past it stops it there too.
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            super.touchesMoved(touches, with: event)
            guard let touch = touches.first, let view else { return }
            stopScrollViewsAtTheirEdge(movingBy: touch.location(in: view) - touch.previousLocation(in: view))
        }

        /// Stops each scroll view under the touch that a move of `delta` pulls past its top or bottom: that is
        /// where the sheet takes over from it. One that doesn't scroll up and down (a pager) is left alone, and one
        /// that scrolls sideways too stops only for a move more up or down than across.
        func stopScrollViewsAtTheirEdge(movingBy delta: CGPoint) {
            guard delta.y != 0 else { return }
            var ancestor = touchedView
            while let current = ancestor, current !== view {
                if let scroll = current as? UIScrollView, scroll.isScrollEnabled {
                    let inset = scroll.adjustedContentInset
                    let top = -inset.top
                    let bottom = max(top, scroll.contentSize.height + inset.bottom - scroll.bounds.height)
                    let scrollsUpAndDown = scroll.alwaysBounceVertical || bottom > top
                    let scrollsAcross = scroll.alwaysBounceHorizontal
                        || scroll.contentSize.width + inset.left + inset.right > scroll.bounds.width
                    let pullsPastAnEdge = delta.y > 0
                        ? scroll.contentOffset.y <= top + 0.5
                        : scroll.contentOffset.y >= bottom - 0.5
                    if scrollsUpAndDown, pullsPastAnEdge, !scrollsAcross || abs(delta.y) >= abs(delta.x) {
                        scroll.isScrollEnabled = false
                        stopped.append(scroll)
                    }
                }
                ancestor = current.superview
            }
        }

        override func reset() {
            super.reset()
            for scroll in stopped { scroll.isScrollEnabled = true }
            stopped.removeAll()
            touchedView = nil
        }
    }

    /// Decides on the finger's first move, before any scroll view under it may start (their pans wait for it to
    /// fail): a drag down stops the scroll views already at their top, a drag up those at their bottom. Then it
    /// fails, and the scroll goes on.
    private final class FirstMoveRecognizer: UIGestureRecognizer {
        weak var gate: GateRecognizer?
        private var waiting = Set<ObjectIdentifier>()

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            super.touchesBegan(touches, with: event)
            var ancestor = gate?.touchedView
            while let current = ancestor, current !== view {
                if let scroll = current as? UIScrollView,
                   waiting.insert(ObjectIdentifier(scroll.panGestureRecognizer)).inserted {
                    scroll.panGestureRecognizer.require(toFail: self)
                }
                ancestor = current.superview
            }
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            super.touchesMoved(touches, with: event)
            if let touch = touches.first, let view {
                gate?.stopScrollViewsAtTheirEdge(movingBy: touch.location(in: view) - touch.previousLocation(in: view))
            }
            state = .failed
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            super.touchesEnded(touches, with: event)
            state = .failed
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            super.touchesCancelled(touches, with: event)
            state = .failed
        }
    }
}

private func - (lhs: CGPoint, rhs: CGPoint) -> CGPoint {
    CGPoint(x: lhs.x - rhs.x, y: lhs.y - rhs.y)
}
