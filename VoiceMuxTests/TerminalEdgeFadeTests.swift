@testable import VoiceMux
import XCTest

final class TerminalEdgeFadeTests: XCTestCase {
    /// The bottom fade mirrors the top one: as tall, measured up from the screen's bottom edge, and as strong,
    /// whatever is at the bottom (the toolbar, the compose bar, the agent's drawer).
    func testTheBottomFadeMirrorsTheTop() {
        for safeAreaTop in [0.0, 20, 47, 59, 62] {
            XCTAssertEqual(
                TerminalEdgeFade.height(of: .bottom, safeAreaTop: safeAreaTop),
                TerminalEdgeFade.height(of: .top, safeAreaTop: safeAreaTop),
                "safe area top \(safeAreaTop)"
            )
            XCTAssertEqual(TerminalEdgeFade.height(of: .top, safeAreaTop: safeAreaTop), (safeAreaTop + 20) / 2)
        }
        XCTAssertEqual(TerminalEdgeFade.style(of: .bottom), TerminalEdgeFade.style(of: .top))
        XCTAssertEqual(TerminalEdgeFade.style(of: .top), .top)
    }
}
