@testable import VoiceMux

extension TmuxSessionController.PaneInfo {
    /// This pane's geometry and state under another pane's ID.
    func copy(id: TmuxPaneID) -> Self {
        Self(
            id: id, windowID: windowID, x: x, y: y, width: width, height: height, columns: columns, rows: rows,
            currentCommand: currentCommand, currentPath: currentPath, phase: phase
        )
    }
}
