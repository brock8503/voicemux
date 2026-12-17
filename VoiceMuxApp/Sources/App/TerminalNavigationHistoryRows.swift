import SwiftUI

/// The History menu's rows, the other lists' rows: each place's go-to arrow, number, window name and, under it, its
/// session and agents. The arrow, the row and its chevron all go to the place; a swipe left opens Edit, its window's
/// actions. Flip, where the other lists have +, goes back to the place before this one.
struct TerminalNavigationHistoryRows: View {
    let context: TerminalNavigationContext
    let topology: TerminalNavigationTopology
    @Binding var editingRowID: String?
    let onClose: () -> Void
    /// Opens a window's actions in the menu: Edit on a place in the session on screen.
    let onEditWindow: (UUID) -> Void

    /// Flip's word, the centered row's 17 pt scaled with the text size.
    @ScaledMetric(relativeTo: .body) private var flipSize: CGFloat = 17

    private var history: TerminalNavigationHistory { context.history }

    var body: some View {
        let rows = TerminalNavigationHistory.rows(
            history.entries,
            serverID: context.currentServerID,
            sessionName: topology.sessionName,
            windows: topology.windows
        )
        let digits = TerminalNavigationIndexColumn.digits(rows.map(\.index))
        ForEach(rows) { row in
            let identifier = "terminal.navigation.history.\(row.title)"
            TerminalNavigationRow(
                identifier: identifier,
                title: row.title,
                index: TerminalNavigationIndexColumn.cell(row.index, digits: digits)?.text,
                indexIsBlank: row.index == nil,
                number: row.index,
                detail: row.sessionName,
                isCurrent: false,
                indicator: nil,
                hasChildren: true,
                clampsText: true,
                agentDots: agentDots(row),
                readsDetail: true,
                onConnect: { go(to: row) },
                onOpen: { go(to: row) },
                onEdit: { edit(row) }
            )
            .terminalNavigationSwipe(rowID: "history.\(row.id)", identifier: identifier, editingRowID: $editingRowID) {
                edit(row)
            }
            // A place on a server that isn't connected: going there reconnects.
            .opacity(row.entry.isConnected ? 1 : 0.45)
        }
        if rows.isEmpty {
            Text("No places yet")
                .font(VoiceMuxFont.font(.footnote))
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                .frame(maxWidth: .infinity, minHeight: TerminalNavigationMenu.rowHeight)
        }
        TerminalNavigationCenteredRow(identifier: "terminal.navigation.flip", label: "Flip") {
            // 17 pt at the default text size, growing with it as the places' names above do; the row grows to hold it.
            Label("Flip", systemImage: "arrow.left.arrow.right").font(.system(size: flipSize, weight: .semibold))
        } action: {
            onClose(); history.flip?()
        }
        .disabled(history.flip == nil)
    }

    /// The live window's agents in the session on screen; another open session's as last heard; none for a place
    /// whose session isn't open.
    private func agentDots(_ row: TerminalNavigationHistory.Row) -> TerminalNavigationAgentDots? {
        if let window = row.window {
            return TerminalNavigationAgentDots(topology.panes(window.id).compactMap(\.agentState))
        }
        return row.entry.isConnected ? TerminalNavigationAgentDots(row.entry.agentStates) : nil
    }

    private func go(to row: TerminalNavigationHistory.Row) {
        onClose()
        if let window = row.window { topology.selectWindow(window.id) } else { history.open(row.entry) }
    }

    /// In the session on screen, the window's actions open in the menu, as Edit on a Windows row does; elsewhere the
    /// app goes to the place first, so its actions act on what is on screen.
    private func edit(_ row: TerminalNavigationHistory.Row) {
        if let window = row.window {
            onEditWindow(window.id)
        } else {
            onClose(); history.edit(row.entry)
        }
    }
}
