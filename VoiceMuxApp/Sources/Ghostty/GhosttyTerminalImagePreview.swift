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

/// How the image preview uses the drawer's room. A drawer short of room (the keyboard up, or a detent that would
/// shrink a picture to a thumbnail) drops the zoom hint and the padding and fits a tall picture to its width, to
/// scroll down, rather than shrinking the whole of it. The header stays as it is.
struct GhosttyTerminalImagePreviewLayout: Equatable {
    enum Fit: Equatable {
        /// The whole picture, centered.
        case whole
        /// The picture at the room's width, its top first.
        case width
    }

    /// A drawer is short of room when it is less tall than this share of its width.
    static let shortRoomRatio: CGFloat = 0.6

    let isSquished: Bool
    let fit: Fit

    init(area: CGSize, picture: CGSize) {
        isSquished = area.width > 0 && area.height > 0 && area.height < area.width * Self.shortRoomRatio
        fit = isSquished ? Self.fit(picture, in: area) : .whole
    }

    /// How much of the drawer the keyboard covers from below. On iOS 26 the sheet stops at the keyboard's top, so
    /// none; before it the sheet keeps its height and the keyboard covers its lower part.
    static func keyboardCover(drawer: CGRect, keyboard: CGRect?) -> CGFloat {
        guard let keyboard, !keyboard.isEmpty, !drawer.isEmpty else { return 0 }
        return min(max(0, drawer.maxY - keyboard.minY), drawer.height).rounded(.up)
    }

    /// At the room's width, a picture taller than the room fits by width; one that fits whole stays whole.
    static func fit(_ picture: CGSize, in room: CGSize) -> Fit {
        guard picture.width > 0, picture.height > 0, room.width > 0 else { return .whole }
        return picture.height * room.width / picture.width > room.height + 0.5 ? .width : .whole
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
    @State private var drawerFrame: CGRect = .zero
    /// The keyboard's frame in screen coordinates, from its last notification: it may already be up as the
    /// preview opens, so it starts from the app-wide tracker's.
    @State private var keyboardFrame: CGRect? = GhosttyKeyboardFrameTracker.shared.lastFrameEnd

    private var keyboardCover: CGFloat {
        GhosttyTerminalImagePreviewLayout.keyboardCover(drawer: drawerFrame, keyboard: keyboardFrame)
    }

    /// The drawer's room above the keyboard.
    private var layout: GhosttyTerminalImagePreviewLayout {
        GhosttyTerminalImagePreviewLayout(
            area: CGSize(width: drawerFrame.width, height: drawerFrame.height - keyboardCover),
            picture: CGSize(width: image.width, height: image.height)
        )
    }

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
                let isSquished = layout.isSquished
                VStack(spacing: 8) {
                    GhosttyTerminalImageZoomView(image: image, fillsWidth: isSquished)
                        .clipShape(RoundedRectangle(cornerRadius: isSquished ? 8 : 12, style: .continuous))
                        .padding(.horizontal, isSquished ? 6 : 14)
                        .padding(.top, isSquished ? 4 : 0)
                    if !isSquished {
                        Text("Pinch or double tap to zoom")
                            .font(VoiceMuxFont.caption)
                            .foregroundStyle(.secondary)
                            .padding(.bottom, 12)
                    }
                }
                .padding(.bottom, keyboardCover)
            }
        )
        // The whole drawer's room, not the picture's, so the room the hint gives back can't flip it back.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { drawerFrame = $0 }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) {
            keyboardFrame = ($0.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardFrame = nil
        }
        .onChange(of: layout.isSquished) { _, isSquished in
            VoiceMuxLog.info(.ui, "imagePreview.squished", [
                "on": isSquished, "fit": "\(layout.fit)", "keyboardCover": keyboardCover,
            ])
        }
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
    let fillsWidth: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> GhosttyAttachmentInteractiveImageView {
        let view = GhosttyAttachmentInteractiveImageView()
        view.configure(image: context.coordinator.uiImage(for: image))
        view.fillsWidth = fillsWidth
        view.pictureIdentifier = "terminal.imagePreview.picture"
        return view
    }

    func updateUIView(_ view: GhosttyAttachmentInteractiveImageView, context: Context) {
        view.configure(image: context.coordinator.uiImage(for: image))
        view.fillsWidth = fillsWidth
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
