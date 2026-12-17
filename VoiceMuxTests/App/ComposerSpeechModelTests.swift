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

    func testEachModelSaysWhetherWordsShowAsYouSpeak() {
        for model in ComposerSpeechModel.allCases {
            XCTAssertTrue(model.detail.contains("Words show as you speak"), model.rawValue)
        }
    }
}
