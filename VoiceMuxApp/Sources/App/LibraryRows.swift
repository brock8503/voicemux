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

struct ActiveSessionLibraryRow: View {
    let session: ActiveTerminalSession

    @Environment(\.agentHomeHighlight) private var agentHighlight
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var isOpening: Bool {
        agentHighlight?.matches(serverID: session.target.server.id, session: session.target.workspace.sessionName) ?? false
    }

    var body: some View {
        HStack(spacing: 12) {
            LibraryHomeRowIcon(systemName: session.target.workspace.backend.homeRowSymbol)

            VStack(alignment: .leading, spacing: 4) {
                Text(session.target.workspace.sessionName)
                    .font(VoiceMuxFont.body)
                    .voicemuxRowLineLimit()
                Text(isOpening ? AgentHomeOpeningRow.subtitle(server: session.target.server.displayName) : session.target.server.displayName)
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .voicemuxRowLineLimit()
                // Beside the names at these sizes the status took the row's middle, and the names broke a letter
                // or two at a time: it goes under them.
                if dynamicTypeSize.isAccessibilitySize {
                    TerminalRuntimeStateIndicator(state: session.runtimeState)
                }
            }

            Spacer()

            if !dynamicTypeSize.isAccessibilitySize {
                TerminalRuntimeStateIndicator(state: session.runtimeState)
            }

            LibraryRowChevron()
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .modifier(AgentHomeOpeningRow(isOpening: isOpening))
    }
}

/// A Home row the agent is opening (`AgentHomeHighlight`): outlined in the agent's accent along its cell's own
/// edge, its subtitle "<server> · opening…".
struct AgentHomeOpeningRow: ViewModifier {
    static func subtitle(server: String) -> String { "\(server) \u{00B7} opening\u{2026}" }

    let isOpening: Bool

    func body(content: Content) -> some View {
        if isOpening {
            // The outline is the cell's background (`homeListRowSurface(opening:session:)`).
            content
                .accessibilityValue("Opening")
        } else {
            content
        }
    }
}

struct SessionLibraryRow: View {
    enum SubtitleMode: Equatable {
        case serverAndLastOpened
        case lastOpenedOnly
    }

    let server: SavedServer
    let workspace: SavedWorkspace
    let runtimeState: TerminalRuntimeState?
    let subtitleMode: SubtitleMode
    /// What the server's last check found wrong with this session's backend.
    var problem: BackendProblem?

    @Environment(\.agentHomeHighlight) private var agentHighlight
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var isOpening: Bool {
        agentHighlight?.matches(serverID: server.id, session: workspace.sessionName) ?? false
    }

    /// At accessibility sizes the time joins the secondary line: trailing, it left the name a few letters a line.
    private var showsTrailingLastOpened: Bool {
        subtitleMode == .serverAndLastOpened && !dynamicTypeSize.isAccessibilitySize
    }

    var body: some View {
        HStack(spacing: 12) {
            LibraryHomeRowIcon(systemName: workspace.backend.homeRowSymbol)

            VStack(alignment: .leading, spacing: 4) {
                Text(workspace.sessionName)
                    .font(VoiceMuxFont.body)
                    .voicemuxRowLineLimit()

                subtitle
            }

            Spacer()

            if let runtimeState {
                TerminalRuntimeStateIndicator(state: runtimeState)
            } else if showsTrailingLastOpened, !isOpening, problem == nil {
                Text(SessionLastOpenedText.shortValue(for: workspace.lastOpenedAt))
                    .font(VoiceMuxFont.callout)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .lineLimit(1)
                    .fixedSize()
            }

            LibraryRowChevron()
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .modifier(AgentHomeOpeningRow(isOpening: isOpening))
    }

    @ViewBuilder
    private var subtitle: some View {
        if isOpening {
            Text(AgentHomeOpeningRow.subtitle(server: server.displayName))
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                .voicemuxRowLineLimit()
        } else if let problem {
            // Wraps rather than truncates: beside a session's state, "Set path" would be cut off.
            Text(problem.sessionRowLine(for: workspace.backend))
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(.orange)
                .lineLimit(2)
        } else {
            lastOpenedSubtitle
        }
    }

    @ViewBuilder
    private var lastOpenedSubtitle: some View {
        switch subtitleMode {
        case .serverAndLastOpened where showsTrailingLastOpened:
            // When it was opened is the row's trailing value, beside the runtime state.
            Text(server.displayName)
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                .voicemuxRowLineLimit()

        case .serverAndLastOpened:
            // One text, so it wraps as a line does rather than as two columns.
            let lastOpened = SessionLastOpenedText.value(for: workspace.lastOpenedAt)
            Text("\(server.displayName) \u{00B7} \(lastOpened)")
                .accessibilityLabel("\(server.displayName), \(lastOpened)")
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                .voicemuxRowLineLimit()

        case .lastOpenedOnly:
            SessionLastOpenedText(date: workspace.lastOpenedAt)
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                .voicemuxRowLineLimit()
        }
    }
}

struct ServerLibraryRow: View {
    let server: SavedServer
    /// nil while the server's first list of sessions is out (`SessionReconciliation.awaitsFirstList`): the row
    /// shows no count until it is known.
    let sessionCount: Int?
    let connectedSessionCount: Int
    let latestWorkspace: SavedWorkspace?

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            LibraryHomeRowIcon(systemName: "server.rack")

            VStack(alignment: .leading, spacing: 4) {
                Text(server.displayName)
                    .font(VoiceMuxFont.body)
                    .voicemuxRowLineLimit()

                Text(server.displayAddress)
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .voicemuxRowLineLimit()
            }

            Spacer(minLength: 0)

            // The session count, as Mail counts a mailbox; VoiceOver reads the whole summary.
            if let sessionCount {
                Text("\(sessionCount)")
                    .font(VoiceMuxFont.callout)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .accessibilityLabel(
                        serverSummary(
                            sessionCount: sessionCount,
                            connectedSessionCount: connectedSessionCount,
                            latestWorkspace: nil
                        )
                    )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private func serverSummary(
    sessionCount: Int,
    connectedSessionCount: Int,
    latestWorkspace: SavedWorkspace?
) -> String {
    var parts = [
        "\(sessionCount) \(sessionCount == 1 ? "session" : "sessions")"
    ]

    if connectedSessionCount > 0 {
        parts.append("\(connectedSessionCount) connected")
    }

    if let latestWorkspace {
        parts.append("latest \(latestWorkspace.sessionName)")
    }

    return parts.joined(separator: " · ")
}
