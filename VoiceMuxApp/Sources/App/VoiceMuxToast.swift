import SwiftUI
import UIKit

/// The queue's toast: a capsule at the top, below the safe area, with the severity's glyph, the line (two lines at
/// most), and its action in the accent. It slides in from the top and fades. At the accessibility sizes the action
/// goes under the line, which then takes the toast's width and as many lines as it needs, in a rounded rectangle.
struct VoiceMuxToast: View {
    let item: VoiceMuxToastItem
    let onAction: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var edge: AnyShapeStyle {
        item.severity.map(AnyShapeStyle.init) ?? AnyShapeStyle(VoiceMuxAppPalette.sectionHeader)
    }

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            surface(RoundedRectangle(cornerRadius: 20, style: .continuous)) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    glyph
                    VStack(alignment: .leading, spacing: 4) {
                        line
                        action
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } else {
            surface(Capsule(style: .continuous)) {
                HStack(spacing: 8) {
                    glyph
                    line
                    action
                }
            }
        }
    }

    private func surface<S: InsettableShape>(_ shape: S, @ViewBuilder content: () -> some View) -> some View {
        content()
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(shape.fill(VoiceMuxAppPalette.rowSurface))
            .overlay(shape.strokeBorder(edge.opacity(VoiceMuxNotice.edgeOpacity), lineWidth: 1))
            .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
            .padding(.horizontal, 16)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("toast")
    }

    private var glyph: some View {
        Image(systemName: item.severity?.systemImage ?? "checkmark.circle.fill")
            .font(VoiceMuxFont.font(.caption, weight: .semibold))
            .foregroundStyle(item.severity.map(AnyShapeStyle.init) ?? AnyShapeStyle(VoiceMuxAccent.fill))
            .accessibilityHidden(true)
    }

    private var line: some View {
        Text(item.text)
            .font(VoiceMuxFont.font(.caption, weight: .medium))
            .foregroundStyle(.primary)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
            .truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
            .accessibilityIdentifier("toast.text")
    }

    @ViewBuilder
    private var action: some View {
        if let action = item.action {
            Button(action.title, action: onAction)
                .font(VoiceMuxFont.font(.caption, weight: .semibold))
                .foregroundStyle(VoiceMuxAccent.fill)
                .buttonStyle(.borderless)
                .frame(minHeight: 32)
                .fixedSize()
                .accessibilityIdentifier("toast.action")
        }
    }
}

/// The queue's toast at the top of the screen, in a window of its own above the app's window and its sheets, so it
/// shows once, over whatever is on screen. The window takes touches only on the toast; everywhere else they go to the
/// app. Shown without becoming key, so focus and the keyboard stay where they are. Below `.alert`, as the shake hint
/// is: `GhosttyKeyboardWindowTracker` takes the first window shown above that as the keyboard's.
@MainActor
final class VoiceMuxToastWindow {
    static let windowLevel = UIWindow.Level.statusBar

    private final class PassthroughWindow: UIWindow {
        /// Where the toast is, in the window's coordinates; touches anywhere else pass through.
        var toastFrame: CGRect = .zero

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            guard toastFrame.contains(point) else { return nil }
            return super.hitTest(point, with: event)
        }
    }

    private let window: PassthroughWindow
    private let host: UIHostingController<VoiceMuxToastLayer>
    private let queue: VoiceMuxToastQueue

    init(scene: UIWindowScene, queue: VoiceMuxToastQueue, theme: TerminalTheme) {
        self.queue = queue
        window = PassthroughWindow(windowScene: scene)
        host = UIHostingController(rootView: VoiceMuxToastLayer(queue: queue, theme: theme, onFrame: { _ in }))
        host.view.backgroundColor = .clear
        window.rootViewController = host
        window.windowLevel = Self.windowLevel
        window.backgroundColor = .clear
        setTheme(theme)
        window.isHidden = false
    }

    func setTheme(_ theme: TerminalTheme) {
        window.overrideUserInterfaceStyle = theme.isLight ? .light : .dark
        host.rootView = VoiceMuxToastLayer(queue: queue, theme: theme) { [weak window] frame in
            window?.toastFrame = frame
        }
    }
}

/// The toast window's content: the current toast at the top, below the safe area, in the app's theme.
struct VoiceMuxToastLayer: View {
    let queue: VoiceMuxToastQueue
    let theme: TerminalTheme
    let onFrame: (CGRect) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let item = queue.current {
                VoiceMuxToast(item: item) {
                    item.action?.run()
                    queue.dismiss()
                }
                .id(item.id)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onFrame($0) }
                .onDisappear { onFrame(.zero) }
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        // Below the top bar's row (the terminal's title, a sheet's Back and Done), not over it: where the terminal's
        // capsules have been.
        .padding(.top, FeedbackShakeHint.topChromeClearance)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.snappy(duration: 0.25), value: queue.current?.id)
        .environment(\.voicemuxAppTheme, theme)
        .font(VoiceMuxFont.body)
    }
}

/// Puts the toast window up in the scene this view is shown in, in `theme`, and keeps it in step with the theme.
struct VoiceMuxToastWindowInstaller: UIViewRepresentable {
    let queue: VoiceMuxToastQueue
    let theme: TerminalTheme

    final class Anchor: UIView {
        var install: ((UIWindowScene) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let scene = window?.windowScene { install?(scene) }
        }
    }

    final class Coordinator {
        var toastWindow: VoiceMuxToastWindow?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.isUserInteractionEnabled = false
        let coordinator = context.coordinator
        anchor.install = { [queue, theme] scene in
            guard coordinator.toastWindow == nil else { return }
            coordinator.toastWindow = VoiceMuxToastWindow(scene: scene, queue: queue, theme: theme)
        }
        return anchor
    }

    func updateUIView(_ anchor: Anchor, context: Context) {
        context.coordinator.toastWindow?.setTheme(theme)
    }
}
