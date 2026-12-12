import XCTest
@testable import VoiceMux

/// The Notice: a problem that stays until it is fixed, in the page's flow, with its words from `ErrorCopy`, at most
/// two actions with the fix first, and a tint of its severity.
@MainActor
final class VoiceMuxNoticeTests: XCTestCase {
    func testANoticeTakesItsWordsFromErrorCopy() {
        let notice = VoiceMuxNotice(
            ErrorCopy.unreachable, severity: .error, systemImage: "network.slash", identifier: "n"
        )
        XCTAssertEqual(notice.title, ErrorCopy.unreachable.title)
        XCTAssertEqual(notice.line, ErrorCopy.unreachable.fix)
    }

    func testAtMostTwoActionsTheFixFirst() {
        let actions = ["Fix", "Try Again", "Third"].map { VoiceMuxNotice.Action(title: $0, identifier: $0) {} }
        let notice = VoiceMuxNotice(
            severity: .error, systemImage: "x", title: "t", line: nil, actions: actions, identifier: "n"
        )
        XCTAssertEqual(notice.actions.map(\.title), ["Fix", "Try Again"])
    }

    func testTheTintIsLighterOnALightTheme() {
        XCTAssertEqual(VoiceMuxNotice.tintOpacity(isLight: true), 0.08)
        XCTAssertEqual(VoiceMuxNotice.tintOpacity(isLight: false), 0.12)
        XCTAssertEqual(VoiceMuxNotice.edgeOpacity, 0.35)
    }

    func testTheCheckFailuresMapToNotices() {
        let unreachable = ServerCheckFailure.unreachable
        XCTAssertEqual(unreachable.noticeTitle, ErrorCopy.unreachable.title)
        XCTAssertEqual(unreachable.noticeLine, ErrorCopy.unreachable.fix)
        XCTAssertEqual(ServerCheckFailure.authentication.noticeTitle, ErrorCopy.credentialsRejected.title)
        XCTAssertEqual(ServerCheckFailure.offline.noticeTitle, ErrorCopy.offline.title)
        XCTAssertEqual(ServerCheckFailure.other.noticeTitle, "Couldn’t check this server")
    }
}
