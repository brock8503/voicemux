import XCTest
@testable import VoiceMux

/// Settings' speech model: Apple's unless another is picked, and only "with terminal words" gets the words.
final class ComposerSpeechModelTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "ComposerSpeechModelTests"

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testAppleIsTheDefaultAndAnUnknownValueFallsBackToIt() {
        XCTAssertEqual(ComposerSpeechModel.current(in: defaults), .apple)
        defaults.set("gone", forKey: ComposerSpeechModel.defaultsKey)
        XCTAssertEqual(ComposerSpeechModel.current(in: defaults), .apple)
    }

    func testAPickIsReadBack() {
        defaults.set(ComposerSpeechModel.appleWithWords.rawValue, forKey: ComposerSpeechModel.defaultsKey)
        XCTAssertEqual(ComposerSpeechModel.current(in: defaults), .appleWithWords)
    }

    func testOnlyTheWordsModelExpectsTerminalWords() {
        XCTAssertFalse(ComposerSpeechModel.apple.expectsTerminalWords)
        XCTAssertTrue(ComposerSpeechModel.appleWithWords.expectsTerminalWords)
    }

    func testEachModelSaysWhenWordsShow() {
        for model in ComposerSpeechModel.allCases {
            let says = model.showsWordsWhileSpeaking ? "Words show as you speak" : "Words show after you tap Stop"
            XCTAssertTrue(model.detail.contains(says), model.rawValue)
        }
    }

    func testOnlyNanoAndParakeetNeedADownloadAndSayTheirSize() {
        XCTAssertEqual(ComposerSpeechModel.allCases.filter(\.needsDownload), [.cohereNano, .parakeetRealtime])
        XCTAssertTrue(ComposerSpeechModel.cohereNano.detail.contains("590 MB"))
        XCTAssertTrue(ComposerSpeechModel.parakeetRealtime.detail.contains("225 MB"))
    }
}
