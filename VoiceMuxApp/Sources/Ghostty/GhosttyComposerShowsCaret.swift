import UIKit

extension GhosttyComposerUITextView {
    /// The text was set from outside the field (dictation's words after Stop, a restored draft): tells `spelling`,
    /// and shows the caret, which sits after the newest words.
    func textWasReplaced(_ spelling: ComposerSpellingModel) {
        tellSpellingOfReplacedText(spelling)
        showCaretWithoutKeyboard()
    }

    /// Room for the clear button came or went, so the lines wrap anew and the caret may move by a line or more:
    /// after Stop the button comes in once the words are set.
    func trailingInsetChanged(to inset: CGFloat) {
        textContainerInset.right = inset
        invalidateIntrinsicContentSize()
        showCaretWithoutKeyboard()
    }

    /// Without the keyboard UIKit doesn't scroll with the caret, so the field would show its first lines rather
    /// than the newest words. Waits a turn for the field's new lines and size; the inset below the last line comes
    /// into view with it.
    private func showCaretWithoutKeyboard() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !isFirstResponder, let caret = selectedTextRange?.end else { return }
            superview?.layoutIfNeeded()
            var shown = caretRect(for: caret)
            shown.size.height += textContainerInset.bottom
            scrollRectToVisible(shown, animated: false)
        }
    }
}
