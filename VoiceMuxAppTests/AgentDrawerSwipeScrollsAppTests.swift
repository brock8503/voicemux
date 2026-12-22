import UIKit
import XCTest
@testable import VoiceMux

/// A swipe up inside the drawer's transcript scrolls it. The sheet's default let a swipe on its content resize it
/// first, so a swipe up meant for the history pulled the drawer up to voice (user report, 2026-12-13; was
/// AgentDrawerSwipeScrollsUITests).
@MainActor
final class AgentDrawerSwipeScrollsAppTests: XCTestCase {
    override func tearDown() async throws {
        await MainActor.run { AgentAppLaunch.tearDown() }
    }

    func testASwipeUpInTheHistoryScrollsItAndLeavesTheDrawerWhereItIs() {
        AgentAppLaunch.launch(script: "review-approval-after-messages")
        XCTAssertNotNil(Sched2.button("agent.dock", timeout: 5))
        Sched2.startDocked()
        // The whole script in before the drawer opens, so it opens one way: the bar reads "Tap to review", and the
        // drawer opens at the card, the transcript's first item, with the twelve replies below it to scroll to.
        // Opened as the replies came, it opened at the card or, before the call, at the foot (sched1e, under a full
        // suite's load), where the old swipe down backed up too little for the row it then watched to stay drawn.
        XCTAssertTrue(AppHarness.spin(timeout: 5, until: Self.isDelivered), "the script's replies never all came")
        XCTAssertNotNil(Sched2.button("agent.dock"))
        XCTAssertTrue(TouchDriver.tap("agent.dock"))
        XCTAssertNotNil(AXDriver.waitFor("agent.drawer", timeout: 3), "no drawer")
        guard let transcript = AXDriver.waitFor("agent.transcript", timeout: 5) else {
            return XCTFail("no transcript")
        }
        // The scroll offset can already be stable while the presenting sheet still intercepts the swipe.
        XCTAssertTrue(AppHarness.waitForTransitions(), "the drawer is still presenting")
        let hasText = AppHarness.spin(timeout: 3) {
            AXDriver.elements(inside: transcript).contains { $0.accessibilityTraits.contains(.staticText) }
        }
        XCTAssertTrue(hasText, "the transcript shows no text")
        guard let drawerTop = AXDriver.waitForSettled("agent.drawer", timeout: 3)?.accessibilityFrame.minY else {
            return XCTFail("no drawer")
        }
        guard let offset = settledOffset() else { return XCTFail("the transcript never held still") }

        // A short swipe can scroll even with resize-first behavior. Check the policy of the presented
        // sheet as well as the actual gesture, so a regression cannot pass just because of swipe velocity.
        let presented = AppHarness.root?.rootViewController?.presentedViewController
        guard let sheet = presented?.sheetPresentationController else { return XCTFail("no presented drawer sheet") }
        XCTAssertFalse(sheet.prefersScrollingExpandsWhenScrolledToEdge, "the drawer expands before scrolling")
        swipeUpTranscript()
        AppHarness.spin(timeout: 1.5)

        XCTAssertNil(AXDriver.find("agent.voice"), "the swipe opened voice")
        let drawerNow = AXDriver.waitForSettled("agent.drawer", timeout: 3)?.accessibilityFrame.minY ?? .nan
        XCTAssertEqual(drawerNow, drawerTop, accuracy: 2, "the swipe moved the drawer")
        // The history's own scroll, which stays readable wherever it goes: a row's label drops out of the lazy
        // stack once it is scrolled well away, and read as nan both for a scroll and for none.
        let offsetNow = settledOffset() ?? .nan
        XCTAssertGreaterThan(offsetNow, offset + 40, "the swipe didn't scroll the history: \(offset) then \(offsetNow)")
    }

    /// Whether the script's start has all reached the session: the call, then its twelve replies, the last one
    /// "part 12 of 12" and final.
    private static func isDelivered() -> Bool {
        guard let transcript = AppHarness.model?.agent.transcript,
              case .agent(_, let text, true)? = transcript.last else { return false }
        let replies = transcript.filter { if case .agent = $0 { true } else { false } }
        return replies.count == 12 && text.contains("part 12 of 12")
    }

    /// The transcript's scroll offset once it and the content's height have held still for two looks 0.1 s apart.
    private func settledOffset() -> CGFloat? {
        var last: CGPoint?
        var settled: CGFloat?
        AppHarness.spin(timeout: 3) {
            guard let scroll = transcriptScrollView(), !scroll.isDragging, !scroll.isDecelerating else {
                last = nil
                return false
            }
            let now = CGPoint(x: scroll.contentOffset.y, y: scroll.contentSize.height)
            defer { last = now }
            if now == last {
                settled = now.x
                return true
            }
            AppHarness.spin(timeout: 0.1)
            return false
        }
        return settled
    }

    /// The transcript's scroll view: the one that carries its identifier.
    private func transcriptScrollView() -> UIScrollView? {
        var found: UIScrollView?
        func walk(_ view: UIView) {
            if found == nil, let scroll = view as? UIScrollView, !scroll.isHidden,
               scroll.accessibilityIdentifier == "agent.transcript" {
                found = scroll
            }
            view.subviews.forEach(walk)
        }
        AppHarness.root?.windowScene?.windows.filter { !$0.isHidden }.forEach(walk)
        return found
    }

    /// A quick swipe up, as XCUITest's swipeUp: across the middle half of the transcript's shown part.
    private func swipeUpTranscript() {
        guard let transcript = AXDriver.waitForSettled("agent.transcript", timeout: 3),
              let drawer = AXDriver.waitForSettled("agent.drawer", timeout: 3), let window = AppHarness.root else {
            return XCTFail("no transcript to swipe")
        }
        // The transcript's element spans its whole scrolled content: keep to the part on screen.
        let shown = transcript.accessibilityFrame.intersection(drawer.accessibilityFrame).intersection(window.bounds)
        let low = CGPoint(x: shown.midX, y: shown.minY + shown.height * 0.75)
        let high = CGPoint(x: shown.midX, y: shown.minY + shown.height * 0.25)
        TouchDriver.drag(from: low, to: high, steps: 6)
    }
}
