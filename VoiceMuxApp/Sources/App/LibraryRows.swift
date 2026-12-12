import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct DisclosureRowLabel: View {
    let title: String
    let systemImage: String

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(VoiceMuxFont.font(.subheadline, weight: .medium))
            .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What a key made on this device means, behind an info button beside it, as iOS puts details beside a
/// Wi-Fi network: the row itself still makes or shows the key.
struct DeviceKeyInfoButton: View {
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented = true
        } label: {
            Image(systemName: "info.circle")
                .font(VoiceMuxFont.body)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("About Secure Enclave keys")
        .accessibilityIdentifier("connection.private-key.device-key-info")
        .popover(isPresented: $isPresented) {
            Text("The private key is generated and used inside this \(UIDevice.current.model)’s security hardware, the Secure Enclave. It can’t be exported or transferred to another device.")
                .font(VoiceMuxFont.footnote)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 280, alignment: .leading)
                .padding()
                .presentationCompactAdaptation(.popover)
        }
    }
}

/// A Home swipe action: its glyph alone, on the theme's accent, the same accent as the rows' glyphs, Delete
/// included. VoiceOver reads `title` among the row's actions.
struct HomeSwipeButton: View {
    let title: String
    let systemImage: String
    var role: ButtonRole?
    let action: () -> Void
    @Environment(\.voicemuxAppTheme) private var theme

    init(_ title: String, systemImage: String, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.role = role
        self.action = action
    }

    var body: some View {
        Button(role: role, action: action) {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
        }
        .tint(theme.map(VoiceMuxAccent.color(for:)) ?? VoiceMuxAccent.fill)
        .accessibilityLabel(title)
    }
}

/// Home's row icon, as Mail's mailbox list draws one: the glyph alone, tinted with the theme's accent.
struct LibraryHomeRowIcon: View {
    let systemName: String
    /// Read from the environment, so a theme change redraws the glyph in the new accent.
    @Environment(\.voicemuxAppTheme) private var theme
    /// The glyph grows with the text beside it, as Mail's do.
    @ScaledMetric(relativeTo: .body) private var size = 18
    @ScaledMetric(relativeTo: .body) private var width = 26

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size))
            .foregroundStyle(theme.map(VoiceMuxAccent.color(for:)) ?? VoiceMuxAccent.fill)
            .frame(width: width)
            .accessibilityHidden(true)
    }
}

extension SessionBackend {
    /// A session's glyph on Home, which names its backend for VoiceOver through the row's label.
    var homeRowSymbol: String {
        switch self {
        case .tmux: "rectangle.split.3x1"
        }
    }
}

/// What a server page says when it has nothing to list, or couldn't list: a glyph, one line, and the one action
/// that fixes it.
struct ServerStateRow: View {
    let systemImage: String
    let message: String
    let messageIdentifier: String
    let actionTitle: String
    let actionIdentifier: String
    /// Colours the glyph when the row reports a problem; nil for a plain state such as no sessions.
    var severity: ErrorSeverity?
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: systemImage)
                    .font(VoiceMuxFont.font(.subheadline, weight: .semibold))
                    .foregroundStyle(
                        severity.map(AnyShapeStyle.init) ?? AnyShapeStyle(VoiceMuxAppPalette.sectionHeader)
                    )
                    .accessibilityHidden(true)
                Text(message)
                    .font(VoiceMuxFont.subheadline)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(messageIdentifier)
            }
            Button(actionTitle, action: action)
                .font(VoiceMuxFont.font(.subheadline, weight: .semibold))
                .foregroundStyle(VoiceMuxAccent.fill)
                .buttonStyle(.borderless)
                .frame(minHeight: 44, alignment: .leading)
                .accessibilityIdentifier(actionIdentifier)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.server.state")
    }
}

struct LibraryEmptyState: View {
    let onAddServer: () -> Void

    var body: some View {
        VoiceMuxUnavailableView(
            title: "No Servers",
            systemImage: "server.rack",
            description: "Add a server to start a session."
        ) {
            LibraryEmptyAddServerButton(action: onAddServer)
        }
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .offset(y: -48)
    }
}

private struct LibraryEmptyAddServerButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Add Server", systemImage: "plus")
        }
        .fontWeight(.semibold)
        .controlSize(.large)
        .voicemuxPrimaryAction()
        .accessibilityIdentifier("library.empty.add-server")
    }
}

/// The chevron at the trailing end of a row a tap opens, drawn as a list's `NavigationLink` draws its own, so a
/// Button row and a link row side by side look alike.
struct LibraryRowChevron: View {
    var body: some View {
        Image(systemName: "chevron.forward")
            .font(.system(.body, weight: .semibold))
            .imageScale(.small)
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }
}
