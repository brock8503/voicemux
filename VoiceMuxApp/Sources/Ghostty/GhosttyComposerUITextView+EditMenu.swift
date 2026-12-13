import UIKit

extension GhosttyComposerUITextView {
    /// Closes the text view's edit menu. A paste taken as an attachment inserts no text, and iOS 18 then showed the
    /// menu (Paste, AutoFill) again over the new attachment's chip, so a tap on the chip pasted the picture a second
    /// time instead of opening it. Closed again on the next turn, after the paste's own handling has run.
    func dismissEditMenus() {
        closeEditMenus()
        DispatchQueue.main.async { [weak self] in self?.closeEditMenus() }
    }

    private func closeEditMenus() {
        for case let interaction as UIEditMenuInteraction in interactions {
            interaction.dismissMenu()
        }
    }
}
