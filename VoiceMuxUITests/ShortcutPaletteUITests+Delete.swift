import XCTest

extension ShortcutPaletteUITests {
    /// Deletes a collection in Edit as a user does: its delete control, then the Delete it brings.
    func deleteCollectionWithNativeControls(named title: String) {
        let row = collectionRow(named: title)
        XCTAssertTrue(row.waitToSettle(), "the \(title) row never came to rest")
        let deleteButton = app.buttons["Delete"].firstMatch
        // On iOS 18 a tap that comes just after a drag's drop is dropped too, though the row no longer moves: the
        // delete control is tapped again if no Delete came.
        for _ in 0..<2 where !deleteButton.exists {
            row.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).tap()
            _ = deleteButton.waitToExist(timeout: 1)
        }
        XCTAssertTrue(deleteButton.waitToExist(timeout: 1), "the \(title) row's delete control brought no Delete")
        deleteButton.tap()
    }
}
