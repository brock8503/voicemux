import SwiftUI
import UIKit

/// Which terminal image, if any, is open in the preview drawer.
struct GhosttyTerminalImagePreviewPresentation: Equatable {
    private(set) var image: GhosttyTerminalImage?

    mutating func open(surfaceID: UUID, image: GhosttyTerminalImage) {
        self.image = image
    }

    mutating func close() {
        image = nil
    }
}

/// A picture tapped in the terminal, in the preview drawer: Share on the left (the system share sheet, Save
/// Image included), its size under its title, and a button on the right that takes the drawer to full height or
/// back. It zooms with a pinch or a double tap and pans when zoomed.
struct GhosttyTerminalImagePreview: View {
    let image: GhosttyTerminalImage
    let theme: TerminalTheme
    /// Where the picture was printed, "session › window › pane"; nil when unknown.
    var location: TerminalLocationTitle? = nil
    @State private var isSharing = false
    @State private var detent: PresentationDetent = .medium

    /// A `UIImage`, not PNG bytes, so the share sheet offers Save Image.
    static func shareItems(for image: GhosttyTerminalImage) -> [Any] {
        [UIImage(cgImage: image.cgImage)]
    }

    /// "640 × 480 · init › voicemux › bash": its size, and where it was printed.
    static func subtitle(for image: GhosttyTerminalImage, location: TerminalLocationTitle? = nil) -> String {
        let size = "\(image.width) \u{00D7} \(image.height)"
        guard let location else { return size }
        let parts = [location.session, location.window, location.pane].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? size : size + " \u{00B7} " + parts.joined(separator: " \u{203A} ")
    }

    var body: some View {
        TerminalPreviewDrawer(
            title: "Image",
            subtitle: Self.subtitle(for: image, location: location),
            titleIdentifier: "terminal.imagePreview.title",
            leading: {
                Button {
                    isSharing = true
                } label: {
                    Image(systemName: "square.and.arrow.up").terminalPreviewDrawerButton()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Share")
                .accessibilityIdentifier("terminal.imagePreview.share")
            },
            trailing: {
                Button {
                    detent = detent == .large ? .medium : .large
                } label: {
                    Image(systemName: detent == .large
                        ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .terminalPreviewDrawerButton()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(detent == .large ? "Half Height" : "Full Height")
                .accessibilityIdentifier("terminal.imagePreview.expand")
            },
            content: {
                VStack(spacing: 8) {
                    GhosttyTerminalImageZoomView(image: image)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .padding(.horizontal, 14)
                    Text("Pinch or double tap to zoom")
                        .font(VoiceMuxFont.caption)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 12)
                }
            }
        )
        // A container, so the buttons keep their own identifiers.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("terminal.imagePreview")
        .sheet(isPresented: $isSharing) {
            GhosttyTerminalImageShareSheet(items: Self.shareItems(for: image))
                .presentationDetents([.medium, .large])
                .ignoresSafeArea()
        }
        .terminalPreviewDrawerPresentation(theme, detent: $detent)
    }
}

/// The zoomable picture.
private struct GhosttyTerminalImageZoomView: UIViewRepresentable {
    let image: GhosttyTerminalImage

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> GhosttyAttachmentInteractiveImageView {
        let view = GhosttyAttachmentInteractiveImageView()
        view.configure(image: context.coordinator.uiImage(for: image))
        return view
    }

    func updateUIView(_ view: GhosttyAttachmentInteractiveImageView, context: Context) {
        view.configure(image: context.coordinator.uiImage(for: image))
    }

    final class Coordinator {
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
    }
}

/// The system share sheet.
struct GhosttyTerminalImageShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
