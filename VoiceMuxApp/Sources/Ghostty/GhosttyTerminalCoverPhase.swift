import SwiftUI
import UIKit

enum GhosttyTerminalCoverPhase: Equatable {
    case visible
    case covered(restoreKeyboard: Bool)
    case restoringKeyboard

    var ownsTerminalInput: Bool {
        if case .covered = self { return true }
        return false
    }

    var isRestoringKeyboard: Bool {
        self == .restoringKeyboard
    }
}
