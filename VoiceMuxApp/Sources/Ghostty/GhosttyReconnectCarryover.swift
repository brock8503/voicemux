import Combine
import SwiftUI
import UIKit

/// What a session's terminal carries from one runtime to the next across a reconnect: the last screen it drew.
/// The root keeps one per session, since a reconnect replaces the screen along with its runtime.
@MainActor
final class GhosttyReconnectCarryover: ObservableObject {
    /// The terminal area's placeholder in the window, which the last screen is taken from.
    fileprivate weak var anchor: UIView?
    /// The last screen, shown dimmed under the reconnecting status until the new runtime draws.
    @Published private(set) var frozenFrame: UIView?

    /// What was typed into the terminal while it reconnected, offered in the composer once it is back.
    @Published private(set) var heldInput = GhosttyHeldInputBuffer()

    var hasFrozenFrame: Bool { frozenFrame != nil }

    func hold(_ bytes: Data) {
        heldInput.append(bytes)
    }

    /// Keyboard or pasted text typed while reconnecting. An armed modifier would make it a control key, so
    /// the caller drops it along with the modifier instead.
    func holdText(_ text: String) {
        hold(Data(text.utf8))
    }

    /// A key pressed while reconnecting, as the bytes it would send: Backspace edits the held text, Return is
    /// dropped, and other keys are escape sequences the held input drops.
    func holdKeyEvent(_ event: GhosttySurfaceKeyEvent) {
        guard event.action != .release else { return }
        if event.keyCode == .backspace {
            hold(Data([0x7F]))
        }
    }

    func takeHeldInput() -> String {
        guard !heldInput.isEmpty else {
            heldInput = GhosttyHeldInputBuffer()
            return ""
        }
        return heldInput.take()
    }

    /// Takes the terminal area as it is on screen now. Keeps the screen already taken if the terminal isn't
    /// on screen, as when a reconnect follows another before the first drew.
    func freeze() {
        guard let anchor, let window = anchor.window, anchor.bounds.width > 0, anchor.bounds.height > 0 else {
            return
        }
        let rect = anchor.convert(anchor.bounds, to: window)
        guard let snapshot = window.resizableSnapshotView(
            from: rect,
            afterScreenUpdates: false,
            withCapInsets: .zero
        ) else {
            return
        }
        keep(snapshot)
    }

    /// Keeps `frame` as the last screen, as `freeze()` does with the one it takes.
    func keep(_ frame: UIView) {
        frozenFrame = frame
    }

    func thaw() {
        guard frozenFrame != nil else { return }
        frozenFrame = nil
    }
}

/// Marks the terminal area for `GhosttyReconnectCarryover.freeze()`.
struct GhosttyReconnectFrameAnchor: UIViewRepresentable {
    let carryover: GhosttyReconnectCarryover

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        carryover.anchor = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        carryover.anchor = view
    }
}

/// The last screen, dimmed, under the reconnecting status.
struct GhosttyFrozenFrameView: UIViewRepresentable {
    let frame: UIView

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.isUserInteractionEnabled = false
        container.clipsToBounds = true
        container.alpha = 0.55
        install(frame, in: container)
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        guard frame.superview !== container else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        install(frame, in: container)
    }

    private func install(_ frame: UIView, in container: UIView) {
        frame.frame = CGRect(origin: .zero, size: frame.bounds.size)
        frame.autoresizingMask = []
        container.addSubview(frame)
    }
}

/// Text typed while reconnecting, drawn grey over the last screen with a dotted underline, so it reads as
/// held and not yet in the terminal.
struct GhosttyHeldInputText: View {
    let text: String
    let underline: Color

    var body: some View {
        Text(text)
            .font(.system(size: 13, design: .monospaced))
            .foregroundStyle(Color.gray)
            .lineLimit(1)
            .truncationMode(.head)
            .padding(.bottom, 2)
            .overlay(alignment: .bottom) {
                Line()
                    .stroke(underline, style: StrokeStyle(lineWidth: 1.5, dash: [2, 2]))
                    .frame(height: 1.5)
            }
            .padding(12)
            .allowsHitTesting(false)
            .accessibilityIdentifier("terminal.heldInput")
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            return path
        }
    }
}
