import UIKit

/// A text field outside the terminal screen that is using the keyboard while the terminal stays on screen and
/// usable, as the agent drawer's composer does above its medium detent.
///
/// While one is editing, the terminal treats the keyboard as someone else's: it doesn't take it back, and a
/// keyboard showing up doesn't make the terminal its owner. A tap on the terminal ends that editing first, so
/// the terminal can take the keyboard as usual.
@MainActor final class VoiceMuxExternalTextInput: ObservableObject {
    static let shared = VoiceMuxExternalTextInput()

    @Published private(set) var isEditing = false
    private weak var editor: UIResponder?

    /// Called by the field once it is first responder.
    func began(_ responder: UIResponder) {
        editor = responder
        if !isEditing { isEditing = true }
    }

    /// Called by the field once it is no longer first responder, or leaves its window.
    func ended(_ responder: UIResponder) {
        guard editor === responder || editor == nil else { return }
        editor = nil
        if isEditing { isEditing = false }
    }

    /// Ends the current field's editing, as a tap elsewhere would.
    func endEditing() {
        guard let editor else {
            if isEditing { isEditing = false }
            return
        }
        if editor.resignFirstResponder() { ended(editor) }
    }
}
