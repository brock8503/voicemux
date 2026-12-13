import XCTest
@testable import VoiceMux

final class LocalNetworkHostTests: XCTestCase {
    func testPrivateAndLinkLocalAddressesAreLocal() {
        let hosts = ["10.0.0.5", "172.16.0.1", "172.31.255.1", "192.168.1.20", "169.254.3.4", "fe80::1", "febf::2"]
        for host in hosts + ["fd12::3"] {
            XCTAssertTrue(LocalNetworkHost.contains(host), host)
        }
    }

    func testLocalNamesAreLocal() {
        for host in ["studio.local", "Studio.LOCAL", "nas"] {
            XCTAssertTrue(LocalNetworkHost.contains(host), host)
        }
    }

    func testPublicAddressesAndNamesAreNot() {
        let hosts = ["example.com", "8.8.8.8", "172.32.0.1", "192.169.1.1", "100.101.102.103", "2001:db8::1", ""]
            + ["localhost", "::1"]
        for host in hosts {
            XCTAssertFalse(LocalNetworkHost.contains(host), host)
        }
    }
}
