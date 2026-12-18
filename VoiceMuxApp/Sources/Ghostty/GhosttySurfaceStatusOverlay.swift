import SwiftUI

struct GhosttySurfaceStatusOverlay: View {
    let projection: GhosttyTerminalStatusOverlayProjection
    let loadingTitle: String
    let sessionName: String
    /// The session's server, as VoiceMux names it.
    let serverName: String
    /// The server is on the home network: an unreachable one may be one iOS isn't allowed to reach yet.
    var serverIsOnLocalNetwork = false
    /// How far the keyboard and the composer cover the terminal's foot (`GhosttyTerminalCoverModel.coverHeight`):
    /// the repair panel sits above them, so it rides up with the keyboard and its buttons are never under the
    /// composer, which would take their taps.
    var bottomCover: CGFloat = 0
    let onReconnect: () -> Void
    let onCloseSession: () -> Void
    let onRestartSession: () -> Void
    let onUpdateCredentials: () -> Void
    let onEditServer: () -> Void
    let onCancel: () -> Void
    let onTrustHostKey: () -> Void

    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// The repair panel's text as tall as it would be: its scroll is no taller, and shorter when the buttons need room.
    @State private var repairTextHeight: CGFloat = 0
    /// More of the repair panel's text is below its scroll's foot.
    @State private var repairTextContinues = false

    var body: some View {
        ZStack(alignment: overlayAlignment) {
            overlayContent
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: overlayAlignment)
        .allowsHitTesting(allowsHitTesting)
    }

    private var overlayAlignment: Alignment {
        switch projection {
        case .failed:
            return .bottom
        case .switching:
            return .center
        case .reconnecting:
            return .top
        default:
            return .topLeading
        }
    }

    private var allowsHitTesting: Bool {
        if case .failed = projection {
            return true
        }

        return false
    }

    @ViewBuilder
    private var overlayContent: some View {
        switch projection {
        case .starting:
            openingSessionOverlay(accessibilityIdentifier: "terminal.status.starting")

        case .switching(let tab):
            switchingCapsule(tab)

        case .reconnecting:
            reconnectingCapsule

        case .waitingForPanes:
            openingSessionOverlay(accessibilityIdentifier: "terminal.status.waiting")

        case .awaitingPaneFrame:
            // For UI tests: the screen holds the frame before the pane, with nothing over it.
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityIdentifier("terminal.status.awaitingPaneFrame")

        case .ready:
            Text("terminal ready")
                .font(VoiceMuxFont.caption2)
                .frame(width: 1, height: 1)
                .opacity(0.01)
                .accessibilityIdentifier("terminal.status.ready")

        case .failed(_, let reason):
            repairPanel(GhosttyRepairPanelContent(
                reason: reason,
                sessionName: sessionName,
                serverName: serverName,
                serverIsOnLocalNetwork: serverIsOnLocalNetwork
            ))
        }
    }

    /// A status capsule with a spinner, while the screen still shows the tab before.
    private func switchingCapsule(_ tab: String) -> some View {
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.mini)
                .tint(Color.white.opacity(0.88))
            HStack(spacing: 0) {
                Text("Switching to ")
                    .fixedSize()
                Text(tab)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .modifier(SpinnerCapsuleStyle(
            accessibilityLabel: "Switching to \(tab)",
            accessibilityIdentifier: "terminal.status.switching"
        ))
    }

    /// The switching capsule, top-center over the last screen, while a new connection comes up.
    private var reconnectingCapsule: some View {
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.mini)
                .tint(Color.white.opacity(0.88))
            Text("Reconnecting…")
                .fixedSize()
        }
        .modifier(SpinnerCapsuleStyle(
            accessibilityLabel: "Reconnecting",
            accessibilityIdentifier: "terminal.status.reconnecting"
        ))
    }

    private func openingSessionOverlay(accessibilityIdentifier: String) -> some View {
        ProgressView(loadingTitle)
            .font(VoiceMuxFont.fixed(15, weight: .medium))
            .foregroundStyle(GhosttySheetPalette.secondary)
            .tint(GhosttySheetPalette.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .padding(.bottom, 84)
            .accessibilityIdentifier(accessibilityIdentifier)
    }

    /// A phone on its side at the accessibility sizes: the buttons, one under another, fill the height between the
    /// toolbar and the keys, so the text goes beside them.
    private var repairPanelIsSideBySide: Bool {
        verticalSizeClass == .compact && dynamicTypeSize.isAccessibilitySize
    }

    private func repairPanel(_ content: GhosttyRepairPanelContent) -> some View {
        Group {
            if repairPanelIsSideBySide {
                HStack(alignment: .top, spacing: 16) {
                    repairPanelScroll(content)
                    VStack(alignment: .leading, spacing: 10) { actionButtons(content) }
                        .fixedSize()
                        .accessibilityIdentifier("terminal.status.failed")
                }
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    repairPanelScroll(content)
                    // In a row while they fit, else one under another.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) { actionButtons(content) }
                        VStack(alignment: .leading, spacing: 10) { actionButtons(content) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("terminal.status.failed")
                }
            }
        }
        .padding(16)
        .frame(maxWidth: repairPanelIsSideBySide ? 760 : 560, alignment: .leading)
        .ghosttyTerminalRepairPanelSurface(edge: content.severity)
        .padding(.horizontal, 18)
        .padding(.bottom, 8 + bottomCover)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    /// The text scrolls when it doesn't fit beside or above the buttons (the largest sizes), so the buttons stay on
    /// screen. Sized from the text it holds, which a ViewThatFits fallback left with no height.
    private func repairPanelScroll(_ content: GhosttyRepairPanelContent) -> some View {
        ScrollView {
            repairPanelText(content)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { repairTextHeight = $0 })
        }
        .frame(maxHeight: repairTextHeight)
        .scrollBounceBehavior(.basedOnSize)
        .fadesItsFootWhileMoreIsBelow($repairTextContinues)
    }

    /// The panel's title, message, detail and host key, above its buttons.
    private func repairPanelText(_ content: GhosttyRepairPanelContent) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: content.systemImage)
                        .font(VoiceMuxFont.font(.title3, weight: .semibold))
                        .imageScale(repairPanelIsSideBySide ? .small : .medium)
                        .foregroundStyle(content.severity)
                        .accessibilityHidden(true)
                        .accessibilityIdentifier("terminal.status.glyph")
                    Text(content.title)
                        .font(VoiceMuxFont.font(.title3, weight: .semibold))
                        .foregroundStyle(GhosttySheetPalette.primary)
                        // One line, but at the accessibility sizes a title of a few words fills it: it wraps there.
                        // On its side two lines fill the whole room, so it shrinks onto one and the message shows.
                        .lineLimit(dynamicTypeSize.isAccessibilitySize && !repairPanelIsSideBySide ? 3 : 1)
                        .minimumScaleFactor(repairPanelIsSideBySide ? 0.4 : 1)
                        .truncationMode(.tail)
                }

                // Body, matched to the phone's 10 pt terminal, is 13.3 pt at the standard size (footnote would be 10);
                // it grows with the text size as the title and buttons do.
                Text(content.message)
                    .font(VoiceMuxFont.font(.body, weight: .medium))
                    .foregroundStyle(GhosttySheetPalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)

                if let detail = content.detail {
                    Text(detail)
                        .font(VoiceMuxFont.font(.caption, weight: .medium))
                        .foregroundStyle(GhosttySheetPalette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("terminal.status.detail")
                }
            }

            if let hostKey = content.hostKey {
                Text(hostKey)
                    .font(VoiceMuxFont.font(.caption, weight: .medium))
                    .foregroundStyle(GhosttySheetPalette.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GhosttySheetPalette.controlFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(GhosttySheetPalette.stroke, lineWidth: 1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // On the text, not the panel: on the panel the scroll view would take it and its texts would lose it.
        .accessibilityIdentifier("terminal.status.failed")
    }

    private func actionButtons(_ content: GhosttyRepairPanelContent) -> some View {
        ForEach(content.actions, id: \.accessibilityIdentifier) { action in
            GhosttyRepairActionButton(
                title: action.title,
                systemName: action.systemImage,
                accessibilityIdentifier: action.accessibilityIdentifier,
                isPrimary: action.isPrimary,
                action: handler(for: action.kind)
            )
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }

    private func handler(for kind: GhosttyRepairPanelContent.Action.Kind) -> () -> Void {
        switch kind {
        case .cancel: onCancel
        case .trustHostKey: onTrustHostKey
        case .updateCredentials: onUpdateCredentials
        case .retry, .reconnect: onReconnect
        case .editServer: onEditServer
        case .close: onCloseSession
        case .restart: onRestartSession
        case .openSettings: openSettings
        }
    }
}

private struct GhosttyRepairActionButton: View {
    let title: String
    let systemName: String
    let accessibilityIdentifier: String
    var isPrimary = false
    let action: () -> Void

    var body: some View {
        Button {
            Haptic.chromeControlPress()
            action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: systemName)
                    .font(.system(size: 13, weight: .semibold))

                Text(title)
                    .font(VoiceMuxFont.font(.subheadline, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            .foregroundStyle(isPrimary ? VoiceMuxAccent.fill : GhosttySheetPalette.primary)
            .padding(.horizontal, 16)
            .frame(height: 38)
        }
        .buttonStyle(GhosttyRepairActionButtonStyle())
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

private struct GhosttyRepairActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .ghosttyTerminalRepairActionSurface(isPressed: configuration.isPressed)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private extension View {
    /// `edge` colours the outline by how bad the problem is, as the glyph is: the theme's red or yellow.
    func ghosttyTerminalRepairPanelSurface(edge: ErrorSeverity? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)
        return repairPanelGlass(shape).overlay {
            if let edge { shape.strokeBorder(edge.opacity(0.7), lineWidth: 1) }
        }
    }

    @ViewBuilder
    private func repairPanelGlass(_ shape: RoundedRectangle) -> some View {
        if #available(iOS 26.0, *) {
            self
                .glassEffect(
                    .regular
                        .tint(GhosttyAttachmentSurfaceStyle.panelGlassTint),
                    in: shape
                )
                .overlay {
                    shape.strokeBorder(GhosttyAttachmentSurfaceStyle.panelGlassStroke, lineWidth: 0.75)
                }
                .shadow(color: GhosttyAttachmentSurfaceStyle.panelGlassShadow, radius: 18, y: 10)
                .contentShape(shape)
        } else {
            self
                .background(.regularMaterial, in: shape)
                .background {
                    shape.fill(GhosttyAttachmentSurfaceStyle.fallbackPanelFill)
                }
                .overlay {
                    shape.strokeBorder(GhosttyAttachmentSurfaceStyle.fallbackPanelStroke, lineWidth: 1)
                }
                .shadow(color: GhosttyAttachmentSurfaceStyle.fallbackShadow, radius: 18, y: 10)
        }
    }

    func ghosttyTerminalRepairActionSurface(isPressed: Bool) -> some View {
        let shape = Capsule()

        return self
            .background(
                isPressed
                    ? GhosttyAttachmentPreviewStyle.controlPressedFill
                    : GhosttyAttachmentPreviewStyle.controlFill,
                in: shape
            )
            .overlay {
                shape.strokeBorder(GhosttyAttachmentPreviewStyle.controlStroke, lineWidth: 1)
            }
            .contentShape(shape)
    }
}

/// The capsule a status with a spinner is drawn in.
private struct SpinnerCapsuleStyle: ViewModifier {
    let accessibilityLabel: String
    let accessibilityIdentifier: String

    func body(content: Content) -> some View {
        content
            .font(VoiceMuxFont.fixed(12, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.88))
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.black.opacity(0.62))
            .clipShape(Capsule())
            .frame(maxWidth: 280)
            .padding(10)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityIdentifier(accessibilityIdentifier)
    }
}
