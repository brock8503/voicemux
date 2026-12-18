import Combine
import SafariServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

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

            RowChevron()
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
            LibraryHomeRowIconAndNames(systemName: workspace.backend.homeRowSymbol) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(workspace.sessionName)
                        .font(VoiceMuxFont.body)
                        .voicemuxRowLineLimit()

                    subtitle
                }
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

            RowChevron()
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
                .foregroundStyle(ErrorSeverity.warning.text)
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
    /// Why its sessions couldn't be listed, under the address; nil while it's fine.
    var status: ServerRowStatus?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            LibraryHomeRowIconAndNames(systemName: "server.rack") { names }

            Spacer(minLength: 0)

            // The session count, as Mail counts a mailbox; VoiceOver reads the whole summary.
            if !dynamicTypeSize.isAccessibilitySize, let sessionCount {
                Text(sessionCount, format: .number)
                    .font(VoiceMuxFont.callout)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                    .accessibilityLabel(summary(sessionCount))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var names: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(server.displayName)
                .font(VoiceMuxFont.body)
                .voicemuxRowLineLimit()

            Text(server.displayAddress)
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                .voicemuxRowLineLimit()

            if let status {
                ServerStatusBadge(status: status)
            }
            // Beside the names at these sizes the count squeezed them into a narrow column: it goes under
            // them, in words, as a recent session's time does.
            if dynamicTypeSize.isAccessibilitySize, let sessionCount {
                Text(summary(sessionCount))
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
        }
    }

    private func summary(_ sessionCount: Int) -> String {
        serverSummary(sessionCount: sessionCount, connectedSessionCount: connectedSessionCount, latestWorkspace: nil)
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
