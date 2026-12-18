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
    var identifier: String?
    let action: () -> Void
    @Environment(\.voicemuxAppTheme) private var theme

    init(
        _ title: String, systemImage: String, role: ButtonRole? = nil, identifier: String? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.role = role
        self.identifier = identifier
        self.action = action
    }

    /// A delete is the system's red, set outright: on iOS 18 the stack's accent tint would otherwise reach it.
    /// Every other swipe is the accent.
    var body: some View {
        if let identifier {
            button.accessibilityIdentifier(identifier)
        } else {
            button
        }
    }

    private var button: some View {
        Button(role: role, action: action) {
            Label(title, systemImage: systemImage)
                .labelStyle(.iconOnly)
        }
        .tint(role == .destructive ? Color(uiColor: .systemRed) : accent)
        .accessibilityLabel(title)
    }

    private var accent: Color { theme.map(VoiceMuxAccent.color(for:)) ?? VoiceMuxAccent.fill }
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

/// A Home row's glyph and names: side by side, or, at the accessibility text sizes, the glyph above, so the names
/// take the row's width rather than a column of a few letters beside it, where a long word broke mid-word.
/// Side by side they are two children of the row's own stack, laid out as they were before this view.
struct LibraryHomeRowIconAndNames<Names: View>: View {
    let systemName: String
    @ViewBuilder let names: () -> Names
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @ViewBuilder var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                LibraryHomeRowIcon(systemName: systemName)
                names()
            }
        } else {
            LibraryHomeRowIcon(systemName: systemName)
            names()
        }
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

/// What a server page says when it has nothing to list: a glyph, one line, and the one action that starts something.
/// A server that couldn't be listed shows a `VoiceMuxNotice` instead.
struct ServerStateRow: View {
    let systemImage: String
    let message: String
    let messageIdentifier: String
    let actionTitle: String
    let actionIdentifier: String
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: systemImage)
                    .font(VoiceMuxFont.font(.subheadline, weight: .semibold))
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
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
