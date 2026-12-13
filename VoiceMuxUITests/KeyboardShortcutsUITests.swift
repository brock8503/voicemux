import XCTest

/// The app's shortcuts outside the terminal: Cmd-N adds a server from Home.
final class KeyboardShortcutsUITests: VoiceMuxUITestCase {
    func testCommandNOpensAddServerFromHome() {
        app.launchEnvironment = Self.seededServerEnvironment
        app.launch()
        XCTAssertTrue(app.buttons["library.add-server"].waitToExist(timeout: 10), "Home didn't come up")
        let host = app.textFields["connection.host"]
        // XCTest can drop the modifier of the first hardware key it types, so a plain key goes first and Cmd-N
        // goes again while the form hasn't come up.
        app.typeKey("w", modifierFlags: [])
        for _ in 0..<3 where !host.exists {
            app.typeKey("n", modifierFlags: .command)
            _ = host.waitToExist(timeout: 3)
        }
        XCTAssertTrue(host.exists, "Cmd-N didn't open Add Server")
    }
}
