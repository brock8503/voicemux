import XCTest

extension VoiceMuxAppUITests {
    /// Cancels the photo picker and waits for the composer's keyboard to come back.
    ///
    /// The picker draws its Cancel button while it is still loading, and on a Mac under load a tap then can land
    /// before the picker takes touches: the picker finishes loading and stays up. So while the keyboard is still
    /// away and the picker's Cancel is still on screen, tap it again.
    func cancelThePhotoPickerUntilTheKeyboardIsBack() -> Bool {
        let cancelPicker = app.buttons["Cancel"].firstMatch
        guard cancelPicker.waitToExist(timeout: 10) else { return false }
        for _ in 0..<3 {
            if cancelPicker.exists && cancelPicker.isHittable {
                cancelPicker.tap()
            }
            if waitForSoftwareKeyboardOnScreen(timeout: 5) {
                return true
            }
        }
        return false
    }
}
