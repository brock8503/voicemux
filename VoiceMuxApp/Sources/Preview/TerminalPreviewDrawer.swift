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
            TerminalPreviewDrawerHairline(style: .separator)
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
