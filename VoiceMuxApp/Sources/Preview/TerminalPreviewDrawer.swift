import SwiftUI

/// The drawer every preview opens in, whatever it shows (a printed path or address, a picture in the terminal, a
/// composer attachment): the chat drawer's sheet, floating at half height with the terminal above it still in
/// use, or at full height; a drag moves it between them and down from half height closes it. Its header is
/// [leading action] title and subtitle [trailing action], with the content below.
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
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// A round header button: Liquid Glass on iOS 26, a material before it.
struct TerminalPreviewDrawerButtonStyle: ViewModifier {
    static let size: CGFloat = 40

    func body(content: Content) -> some View {
        let label = content
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: Self.size, height: Self.size)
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

    /// The drawer's sheet: the chat drawer's detents, grabber, background and colours.
    func terminalPreviewDrawerPresentation(
        _ theme: TerminalTheme,
        detent: Binding<PresentationDetent>
    ) -> some View {
        presentationDetents([.medium, .large], selection: detent)
            .presentationDragIndicator(.visible)
            .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            .voicemuxSheetPresentationBackground()
            .ghosttyTerminalChromePresentation(theme)
    }
}
