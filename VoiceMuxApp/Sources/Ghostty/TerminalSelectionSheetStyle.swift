import SwiftUI
import UIKit

enum TerminalSelectionSheetPalette {
    static let row = Color(uiColor: .secondarySystemFill)
    static let stroke = Color.primary.opacity(0.12)
    static let controlFill = Color(uiColor: .secondarySystemFill)
    static let primary = Color.primary.opacity(0.92)
    static let secondary = Color.secondary
    static let tertiary = Color.secondary.opacity(0.56)
}

/// A selection sheet's layout: its content's side padding and the action bar at its foot.
enum TerminalSelectionSheetLayout {
    static let horizontalContentPadding: CGFloat = 16
    static let contentToActionsSpacing: CGFloat = 16
    static let actionBarHeight: CGFloat = 44
    static let actionsBottomPadding: CGFloat = 8

    static func contentWidth(availableWidth: CGFloat) -> CGFloat {
        guard availableWidth.isFinite else { return 1 }
        return max(1, availableWidth - horizontalContentPadding * 2)
    }
}

// Existing non-selector sheets keep their established palette name and styling.
typealias GhosttySheetPalette = TerminalSelectionSheetPalette

struct TerminalSelectionSheetActionButton: View {
    let title: String
    let systemName: String
    let accessibilityIdentifier: String
    let action: (() -> Void)?

    var body: some View {
        let button = Button {
            Haptic.tap()
            action?()
        } label: {
            Label(title, systemImage: systemName)
                .font(VoiceMuxFont.font(.body, weight: .semibold))
                .foregroundStyle(TerminalSelectionSheetPalette.primary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityIdentifier(accessibilityIdentifier)
        .disabled(action == nil)

        if #available(iOS 26.0, *) {
            button
                .buttonStyle(.glass)
                .buttonSizing(.flexible)
                .controlSize(.regular)
        } else {
            button
                .buttonStyle(.bordered)
                .controlSize(.regular)
        }
    }
}
