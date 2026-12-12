import Foundation
@testable import VoiceMux
import XCTest

/// Settings' "Prepare microphone early" experiment: with it on, the dictation warm-up also builds and prepares the
/// audio engine, so a tap only starts it; with it off, nothing is built ahead, as before. The prepared engine goes
/// when the composer closes or the app goes to the background.
final class GhosttyEarlyMicrophoneTests: XCTestCase {
    private var isOn = false
    private var made: [FakeEngine] = []
    private var nextFailsToPrepare = false
    private let center = NotificationCenter()
    private var early: GhosttyEarlyMicrophone<FakeEngine>!

    override func setUp() {
        super.setUp()
        early = GhosttyEarlyMicrophone(
            isEnabled: { [unowned self] in isOn },
            makeEngine: { [unowned self] in
                let engine = FakeEngine()
                engine.prepares = !nextFailsToPrepare
                nextFailsToPrepare = false
                made.append(engine)
                return engine
            },
            notificationCenter: center
        )
    }

    func testWithTheExperimentOffNothingIsPreparedAhead() {
        early.prepareIfEnabled()
        early.drain()
        XCTAssertTrue(made.isEmpty, "an engine was built with the experiment off")
        XCTAssertNil(early.takePrepared())
    }

    func testWithItOnTheWarmUpPreparesOneEngineTheCaptureTakesOnce() throws {
        isOn = true
        early.prepareIfEnabled()
        early.prepareIfEnabled()
        early.drain()
        XCTAssertEqual(made.count, 1)
        XCTAssertEqual(made.first?.prepared, 1)
        let taken: FakeEngine = try XCTUnwrap(early.takePrepared())
        XCTAssertTrue(taken === made.first)
        XCTAssertNil(early.takePrepared(), "the engine was handed out twice")
        XCTAssertEqual(taken.released, 0, "the capture's engine was released under it")
    }

    func testClosingTheComposerReleasesThePreparedEngine() {
        isOn = true
        early.prepareIfEnabled()
        early.release("composerClosed")
        early.drain()
        XCTAssertEqual(made.first?.released, 1)
        XCTAssertNil(early.takePrepared())
    }

    func testGoingToTheBackgroundReleasesThePreparedEngine() {
        isOn = true
        early.prepareIfEnabled()
        early.drain()
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        early.drain()
        XCTAssertEqual(made.first?.released, 1)
        XCTAssertNil(early.takePrepared())
    }

    func testAnEngineWhoseInputChangedIsDroppedRatherThanUsed() {
        isOn = true
        early.prepareIfEnabled()
        early.drain()
        made.first?.matches = false
        XCTAssertNil(early.takePrepared(), "an engine prepared for another input was used")
        XCTAssertEqual(made.first?.released, 1)
    }

    func testAnEngineThatCouldNotPrepareIsNotKept() {
        isOn = true
        nextFailsToPrepare = true
        early.prepareIfEnabled()
        early.drain()
        XCTAssertNil(early.takePrepared(), "an engine that failed to prepare was kept")
        XCTAssertEqual(made.first?.released, 1, "an engine that failed to prepare wasn't let go")
        early.prepareIfEnabled()
        early.drain()
        XCTAssertNotNil(early.takePrepared(), "the next warm-up prepared none")
    }

    func testTheExportsHeaderSaysWhetherTheExperimentWasOn() {
        func header(_ isOn: Bool) -> String {
            var header = VoiceMuxLaunchHeader(
                appVersion: "1", build: "2", ghosttyKit: "k", systemVersion: "s", deviceModel: "d", locale: "l"
            )
            header.prepareMicrophoneEarly = isOn
            return VoiceMuxLogExport.text(
                header: header, date: Date(timeIntervalSince1970: 0), sessions: [], ring: "", systemLogFallback: [],
                reconnectLog: ""
            )
        }
        XCTAssertTrue(header(true).contains("\nPrepare microphone early: on\n"))
        XCTAssertTrue(header(false).contains("\nPrepare microphone early: off\n"))
    }
}

private final class FakeEngine: GhosttyEarlyEngine, @unchecked Sendable {
    var prepared = 0
    var released = 0
    var matches = true
    var prepares = true

    func prepareAhead() -> Bool {
        prepared += 1
        return prepares
    }

    func matchesCurrentInput() -> Bool { matches }
    func releaseAhead() { released += 1 }
}
