import XCTest
@testable import VoiceMux

/// `resize-pane` is allowed in one form only: one direction, an optional pane target and an optional count of
/// cells. Every other resize, and any form a format or a second flag could change, is still refused.
final class TmuxEscapeHatchPolicyResizeTests: XCTestCase {
    func testAResizeInOneDirectionIsAllowed() {
        for command in ["resize-pane -L", "resize-pane -R 5", "resize-pane -U 1", "resize-pane -D 10",
                        "resizep -L 3", "resize-pane -t %7 -L 5", "resize-pane -L -t %7 5", "resize-pane -t %7 -D"] {
            XCTAssertEqual(TmuxEscapeHatchPolicy.check(command), .allowed, command)
        }
    }

    func testEveryOtherResizeIsStillRefused() {
        for command in ["resize-pane", "resize-pane -Z", "resize-pane -x 10", "resizep -t %1 -x 10", "resize-pane -y 5",
                        "resize-pane -L 5 -x 3", "resize-pane -L -R", "resize-pane -LR", "resize-pane -L5",
                        "resize-pane -M", "resize-pane -T", "resize-pane -L -Z", "resize-pane -L five",
                        "resize-pane -L 5 6", "resize-pane -L -5", "resize-pane -L '#{pane_width}'",
                        "resize-pane -t '#{pane_id}' -L", "resize-pane -t '#{E:@x}' -L", "resize-pane -L -- 5",
                        "resize-pane -t %1 -t %2 -L", "resize-window -L 5", "resize-pane -L 99999999999999999999"] {
            guard case .denied = TmuxEscapeHatchPolicy.check(command) else { return XCTFail("\(command) was allowed") }
        }
    }
}
