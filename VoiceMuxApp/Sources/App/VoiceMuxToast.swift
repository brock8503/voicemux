import SwiftUI

/// The queue's toast: a capsule at the top, below the safe area, with the severity's glyph, the line (two lines at
/// most), and its action in the accent. It slides in from the top and fades.
struct VoiceMuxToast: View {
    let item: VoiceMuxToastItem
    let onAction: () -> Void

    private var edge: AnyShapeStyle {
        item.severity.map(AnyShapeStyle.init) ?? AnyShapeStyle(VoiceMuxAppPalette.sectionHeader)
    }

    var body: some View {
        let shape = Capsule(style: .continuous)
        HStack(spacing: 8) {
            Image(systemName: item.severity?.systemImage ?? "checkmark.circle.fill")
                .font(VoiceMuxFont.font(.caption, weight: .semibold))
                .foregroundStyle(item.severity.map(AnyShapeStyle.init) ?? AnyShapeStyle(VoiceMuxAccent.fill))
                .accessibilityHidden(true)
            Text(item.text)
                .font(VoiceMuxFont.font(.caption, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .truncationMode(.tail)
                .accessibilityIdentifier("toast.text")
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
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(shape.fill(VoiceMuxAppPalette.rowSurface))
        .overlay(shape.strokeBorder(edge.opacity(VoiceMuxNotice.edgeOpacity), lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
        .padding(.horizontal, 16)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("toast")
    }
}

private struct VoiceMuxToastOverlay: ViewModifier {
    let queue: VoiceMuxToastQueue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            ZStack {
                if let item = queue.current {
                    VoiceMuxToast(item: item) {
                        item.action?.run()
                        queue.dismiss()
                    }
                    .id(item.id)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }
            }
            .padding(.top, 8)
            .animation(.snappy(duration: 0.25), value: queue.current?.id)
        }
    }
}

extension View {
    /// Shows the queue's toast over this view, at its top.
    func voicemuxToast(_ queue: VoiceMuxToastQueue) -> some View {
        modifier(VoiceMuxToastOverlay(queue: queue))
    }
}
