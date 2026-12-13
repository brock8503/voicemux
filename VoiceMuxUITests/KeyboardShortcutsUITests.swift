import XCTest

/// The app's two shortcuts outside the terminal: Cmd-N adds a server from Home, and Escape closes or cancels a
/// sheet. The terminal keeps Escape for the shell; no shortcut is bound there.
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

    func testEscapeClosesAddServer() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("XCTest's Escape never reaches the app on the simulator (backlog 136); runs on a device only")
        #else
        app.launchEnvironment = Self.seededServerEnvironment
        app.launch()
        let add = app.buttons["library.add-server"]
        XCTAssertTrue(add.waitToExist(timeout: 10), "Home didn't come up")
        add.tap()
        let host = app.textFields["connection.host"]
        XCTAssertTrue(host.waitToSettle(timeout: 5), "Add Server didn't open")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(host.waitToDisappear(timeout: 5), "Escape didn't close Add Server")
        XCTAssertTrue(add.waitToExist(timeout: 3), "Home didn't come back")
        #endif
    }
}
