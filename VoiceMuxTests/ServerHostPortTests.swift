import XCTest
@testable import VoiceMux

/// A host typed as in a URL or an ssh command, with its port ("example.com:2222") or an IPv6 address in brackets
/// ("[::1]"), is saved as a host and a port: the connection looks the host up by name, and the lookup knows
/// neither form, so such a host could never be reached and its port was dropped.
final class ServerHostPortTests: XCTestCase {
    func testABracketedAddressIsSavedWithoutItsBrackets() {
        let cases = ["[::1]": "::1", "[fe80::1%en0]": "fe80::1%en0", " [2001:db8::5] ": "2001:db8::5"]
        for (typed, saved) in cases {
            XCTAssertEqual(savedHost(typed), saved, typed)
        }
    }

    func testAPortTypedAfterTheHostIsSavedAsThePort() {
        let cases = [
            "example.com:2222": "example.com", "192.168.1.10:22": "192.168.1.10", "[::1]:2200": "::1",
            "[fe80::1%en0]:2022": "fe80::1%en0"
        ]
        for (typed, saved) in cases {
            XCTAssertEqual(savedHost(typed), saved, typed)
            XCTAssertEqual(savedPort(typed), Int(typed.split(separator: ":").last ?? ""), typed)
        }
    }

    func testABareIPv6AddressKeepsItsColonsAndPort22() {
        for host in ["::1", "fe80::1", "2001:db8::22"] {
            XCTAssertEqual(savedHost(host), host, host)
            XCTAssertEqual(savedPort(host), 22, host)
        }
    }

    func testOtherHostsAreSavedAsTyped() {
        for host in ["::1", "fe80::1%en0", "example.com", "192.168.1.10", "my-mac.local"] {
            XCTAssertEqual(savedHost(host), host, host)
        }
    }

    /// The check for whether the server's last executable check still applies compares the host it would save.
    func testABracketedDraftNamesTheSameServerAsItsAddress() {
        let server = SavedServer(displayName: "A", host: "::1", username: "demo", identityID: UUID())
        var draft = draft(host: "[::1]")
        XCTAssertTrue(draft.checksSameExecutable(as: server, for: .tmux))
        draft.host = "[::2]"
        XCTAssertFalse(draft.checksSameExecutable(as: server, for: .tmux))
    }

    private func savedHost(_ typed: String) -> String? {
        saved(typed)?.host
    }

    private func savedPort(_ typed: String) -> Int? {
        saved(typed)?.port
    }

    private func saved(_ typed: String) -> ValidatedTmuxServerDraft? {
        guard case .valid(let server) = TmuxConnectionDraftValidator.validateServer(
            draft(host: typed),
            existingServerID: nil
        ) else { return nil }
        return server
    }

    private func draft(host: String) -> TmuxConnectionDraft {
        var draft = TmuxConnectionDraft()
        draft.displayName = "Laptop"
        draft.host = host
        draft.username = "demo"
        draft.password = "demo-password"
        return draft
    }
}
