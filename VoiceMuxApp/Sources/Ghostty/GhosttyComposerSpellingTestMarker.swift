import SwiftUI

#if DEBUG
/// Under UI testing, the words the composer underlines (XCUITest can't see an underline) and the last selection.
struct ComposerSpellingTestMarker: View {
    @ObservedObject var model: ComposerSpellingModel
    let identifier: String

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel(model.selectionProbe)
            .accessibilityValue(model.flaggedWords.joined(separator: " "))
            .accessibilityIdentifier(identifier)
    }
}
#endif
