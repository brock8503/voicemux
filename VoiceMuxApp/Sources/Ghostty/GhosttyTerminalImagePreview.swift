import SwiftUI
import UIKit

/// Which terminal image, if any, is open full screen.
struct GhosttyTerminalImagePreviewPresentation: Equatable {
    private(set) var image: GhosttyTerminalImage?

    mutating func open(surfaceID: UUID, image: GhosttyTerminalImage) {
        self.image = image
    }

    mutating func close() {
        image = nil
    }
}

/// A picture tapped in the terminal, full screen. It zooms with a pinch or a double tap and pans when zoomed;
/// the close button or a swipe down while unzoomed puts it away, and Share offers the system share sheet,
/// Save Image included.
struct GhosttyTerminalImagePreview: View {
    let image: GhosttyTerminalImage
    let onClose: () -> Void
    @State private var isSharing = false
    @State private var dragOffset: CGFloat = 0

    /// How far a swipe down, or where its fling would end, must reach to put the preview away.
    static let swipeDismissDistance: CGFloat = 120

    static func dismissesOnSwipe(translation: CGFloat, predictedEnd: CGFloat) -> Bool {
        translation > swipeDismissDistance || predictedEnd > swipeDismissDistance * 2
    }

    /// A `UIImage`, not PNG bytes, so the share sheet offers Save Image.
    static func shareItems(for image: GhosttyTerminalImage) -> [Any] {
        [UIImage(cgImage: image.cgImage)]
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black
                .opacity(1 - min(Double(dragOffset) / 400, 0.6))
                .ignoresSafeArea()

            GhosttyTerminalImageZoomView(
                image: image,
                onSwipeChanged: { dragOffset = max(0, $0) },
                onSwipeEnded: { translation, predictedEnd in
                    if Self.dismissesOnSwipe(translation: translation, predictedEnd: predictedEnd) {
                        onClose()
                    } else {
                        withAnimation(.spring) { dragOffset = 0 }
                    }
                }
            )
            .offset(y: dragOffset)
            .ignoresSafeArea()

            topBar
                .opacity(dragOffset > 0 ? 0 : 1)
        }
        // A container, so the close and share buttons keep their own identifiers.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("terminal.imagePreview")
        .sheet(isPresented: $isSharing) {
            GhosttyTerminalImageShareSheet(items: Self.shareItems(for: image))
                .presentationDetents([.medium, .large])
                .ignoresSafeArea()
        }
    }

    private var topBar: some View {
        HStack {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Close")
            .accessibilityIdentifier("terminal.imagePreview.close")

            Spacer()

            Button {
                isSharing = true
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Share")
            .accessibilityIdentifier("terminal.imagePreview.share")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 8)
    }
}

/// The zoomable picture, with a downward pan that only starts while the picture is unzoomed, so panning a
/// zoomed picture never dismisses it.
private struct GhosttyTerminalImageZoomView: UIViewRepresentable {
    let image: GhosttyTerminalImage
    let onSwipeChanged: (CGFloat) -> Void
    let onSwipeEnded: (_ translation: CGFloat, _ predictedEnd: CGFloat) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> GhosttyAttachmentInteractiveImageView {
        let view = GhosttyAttachmentInteractiveImageView()
        view.configure(image: context.coordinator.uiImage(for: image))
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.delegate = context.coordinator
        view.addGestureRecognizer(pan)
        context.coordinator.view = view
        return view
    }

    func updateUIView(_ view: GhosttyAttachmentInteractiveImageView, context: Context) {
        context.coordinator.onSwipeChanged = onSwipeChanged
        context.coordinator.onSwipeEnded = onSwipeEnded
        view.configure(image: context.coordinator.uiImage(for: image))
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        weak var view: GhosttyAttachmentInteractiveImageView?
        var onSwipeChanged: (CGFloat) -> Void = { _ in }
        var onSwipeEnded: (CGFloat, CGFloat) -> Void = { _, _ in }
        private var imageID: UUID?
        private var cachedImage: UIImage?

        /// One `UIImage` per terminal image, so a redraw neither rebuilds it nor resets the zoom.
        func uiImage(for image: GhosttyTerminalImage) -> UIImage {
            if let cachedImage, imageID == image.id { return cachedImage }
            let uiImage = UIImage(cgImage: image.cgImage)
            imageID = image.id
            cachedImage = uiImage
            return uiImage
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer, let view, view.isFitted else { return false }
            let velocity = pan.velocity(in: view)
            return velocity.y > 0 && velocity.y > abs(velocity.x)
        }

        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            true
        }

        @objc
        func handlePan(_ pan: UIPanGestureRecognizer) {
            let translation = pan.translation(in: pan.view).y
            switch pan.state {
            case .changed:
                onSwipeChanged(translation)
            case .ended:
                let predictedEnd = translation + pan.velocity(in: pan.view).y * 0.2
                onSwipeEnded(translation, predictedEnd)
            case .cancelled, .failed:
                onSwipeEnded(0, 0)
            default:
                break
            }
        }
    }
}

/// The system share sheet.
private struct GhosttyTerminalImageShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
