import XCTest
@testable import VoiceMux

final class VoiceMuxSmokeTests: XCTestCase {
    @MainActor
    func testRootViewInitializes() {
        _ = RootView()
    }
}
