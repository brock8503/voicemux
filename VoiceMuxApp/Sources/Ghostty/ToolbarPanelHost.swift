import SwiftUI
import UIKit

/// A clear UIKit button over a toolbar key's label that opens a panel of our own above the key, as `ToolbarMenuHost`
/// opens UIKit's menu, and says when it opens and closes. The panel goes over the key's window, on a clear layer that
/// closes it on a tap or a swipe down anywhere outside it, so the keyboard and the terminal stay as they are.
struct ToolbarPanelHost: UIViewRepresentable {
    /// The panel's content, given the way to close it.
    let panel: @MainActor (_ dismiss: @escaping () -> Void) -> AnyView
    let isEnabled: Bool
    let accessibilityLabel: String
    let accessibilityHint: String
    let accessibilityValue: String?
    let accessibilityIdentifier: String
    let onShowShortcuts: (() -> Void)?
    let onOpenChange: (Bool) -> Void

    func makeUIView(context: Context) -> PanelButton {
        let button = PanelButton(type: .custom)
        button.addAction(UIAction { [weak button] _ in button?.togglePanel() }, for: .touchUpInside)
        return button
    }

    func updateUIView(_ button: PanelButton, context: Context) {
        button.panel = panel
        button.onOpenChange = onOpenChange
        button.isEnabled = isEnabled
        button.accessibilityLabel = accessibilityLabel
        button.accessibilityHint = accessibilityHint
        button.accessibilityValue = accessibilityValue
        button.accessibilityIdentifier = accessibilityIdentifier
        button.accessibilityCustomActions = onShowShortcuts.map { show in
            [UIAccessibilityCustomAction(name: "Open Shortcuts") { _ in
                show()
                return true
            }]
        }
    }

    static func dismantleUIView(_ button: PanelButton, coordinator: ()) {
        button.closePanel()
    }

    final class PanelButton: UIButton {
        var panel: (@MainActor (_ dismiss: @escaping () -> Void) -> AnyView)?
        var onOpenChange: ((Bool) -> Void)?
        private var overlay: UIHostingController<ToolbarPanelOverlay>?

        func togglePanel() {
            if overlay == nil { openPanel() } else { closePanel() }
        }

        private func openPanel() {
            guard let window, let panel else { return }
            let close: () -> Void = { [weak self] in self?.closePanel() }
            let host = UIHostingController(rootView: ToolbarPanelOverlay(
                anchor: convert(bounds, to: window),
                topInset: window.safeAreaInsets.top,
                keepClear: Array(ToolbarPanelClearance.voiceOrbs.values),
                content: panel(close),
                dismiss: close
            ))
            // The overlay works in the window's coordinates, the key's frame among them. It goes over the window's
            // root view rather than in it: SwiftUI's hosting views take no subviews.
            host.safeAreaRegions = []
            host.view.backgroundColor = .clear
            host.view.frame = window.bounds
            host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            window.addSubview(host.view)
            overlay = host
            onOpenChange?(true)
            UIAccessibility.post(notification: .screenChanged, argument: host.view)
        }

        func closePanel() {
            guard let overlay else { return }
            self.overlay = nil
            overlay.view.removeFromSuperview()
            onOpenChange?(false)
            UIAccessibility.post(notification: .screenChanged, argument: self)
        }

        override func willMove(toWindow newWindow: UIWindow?) {
            super.willMove(toWindow: newWindow)
            if newWindow == nil { closePanel() }
        }
    }
}

/// The layer over the window while a toolbar panel is open: clear, closing the panel on a tap or a swipe down
/// outside it, or when the window turns; the panel stands on the key, centred over it where the screen allows.
struct ToolbarPanelOverlay: View {
    /// The key's frame, in the window's coordinates.
    let anchor: CGRect
    let topInset: CGFloat
    /// What the panel stands clear of, in the window's coordinates: the agent's voice orb, which draws over it.
    var keepClear: [CGRect] = []
    let content: AnyView
    let dismiss: () -> Void

    /// Room between the panel and the key, and between the panel and the screen's edges.
    static let gap: CGFloat = 8
    static let margin: CGFloat = 12

    /// Most of the screen's width, up to 360 points in portrait and 420 in landscape.
    static func width(for screen: CGSize) -> CGFloat {
        min(screen.width * 0.88, screen.width > screen.height ? 420 : 360).rounded(.down)
    }

    /// At most a little over half the screen's height, about a dozen rows on a phone in portrait.
    static func maxHeight(for screen: CGSize) -> CGFloat {
        (screen.height * 0.55).rounded(.down)
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let width = Self.width(for: size)
            let x = min(max(anchor.midX, Self.margin + width / 2), size.width - Self.margin - width / 2)
            let room = { (bottom: CGFloat) in min(max(0, bottom - topInset - Self.margin), Self.maxHeight(for: size)) }
            let onKey = anchor.minY - Self.gap
            let bottom = Self.bottom(
                onKey, keepingClearOf: keepClear,
                panel: CGRect(x: x - width / 2, y: onKey - room(onKey), width: width, height: room(onKey))
            )
            let height = room(bottom)
            ZStack(alignment: .topLeading) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(perform: dismiss)
                    .gesture(Self.swipeDown(dismiss))
                    // VoiceOver closes the panel with its escape gesture, and reaches the rest of the screen.
                    .accessibilityHidden(true)
                content
                    .frame(width: width, height: height, alignment: .bottom)
                    .position(x: x, y: bottom - height / 2)
            }
            .onChange(of: size) { old, new in
                // A turn; the first layout, from no size, isn't one.
                if old.width > 0, old != new { dismiss() }
            }
        }
        .ignoresSafeArea()
        .accessibilityAction(.escape) { dismiss() }
    }

    /// Where the panel's bottom goes: `onKey`, a gap above the key, or a gap above whatever of `keepClear` the
    /// panel standing on the key would run over.
    static func bottom(_ onKey: CGFloat, keepingClearOf keepClear: [CGRect], panel: CGRect) -> CGFloat {
        keepClear.filter { !$0.isEmpty && panel.intersects($0) }.map { $0.minY - gap }.reduce(onKey, min)
    }

    /// A swipe down that closes the panel.
    static func swipeDown(_ dismiss: @escaping () -> Void) -> some Gesture {
        DragGesture(minimumDistance: 20).onEnded { drag in
            if drag.translation.height > 40 { dismiss() }
        }
    }
}

/// Where things a toolbar panel stands clear of are on screen, in the window's coordinates.
@MainActor
enum ToolbarPanelClearance {
    /// The agent's voice orbs by the toolbar while the agent is idle, each by the view that shows it, so one going
    /// leaves the others.
    static var voiceOrbs: [UUID: CGRect] = [:]
}

extension View {
    /// A toolbar panel's surface: the toolbar's glass, rounded as the shortcut palette's panel, with a solid fill
    /// before iOS 26.
    @ViewBuilder
    func toolbarPanelSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        if #available(iOS 26.0, *) {
            self
                .glassEffect(.regular.tint(GhosttyPhoneChromePalette.toolbarGlassTint), in: shape)
                .overlay { shape.strokeBorder(GhosttyPhoneChromePalette.toolbarGlassStroke, lineWidth: 0.75) }
                .shadow(color: GhosttyPhoneChromePalette.toolbarGlassShadow, radius: 18, y: 10)
                .contentShape(shape)
        } else {
            self
                .background(.regularMaterial, in: shape)
                .background { shape.fill(GhosttyPhoneChromePalette.toolbarFallbackFill) }
                .overlay { shape.strokeBorder(GhosttyPhoneChromePalette.toolbarStroke, lineWidth: 1) }
                .shadow(color: GhosttyPhoneChromePalette.toolbarShadow, radius: 18, y: 10)
                .contentShape(shape)
        }
    }
}
