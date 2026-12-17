import XCTest
@testable import VoiceMux

/// The words dictation is told to expect: the user's tmux words, then terminal words, at most `limit`.
@MainActor
final class ComposerDictationWordsTests: XCTestCase {
    override func tearDown() {
        ComposerDictationWords.update(providerWords: [String]())
        super.tearDown()
    }

    func testUserWordsComeBeforeTerminalWords() {
        let phrases = ComposerDictationWords.phrases(providerWords: ["zeta", "deploy-prod"])

        XCTAssertEqual(Array(phrases.prefix(3)), ["deploy-prod", "zeta", "tmux"])
        XCTAssertTrue(phrases.contains("kubectl"))
        XCTAssertTrue(phrases.contains("TODO"))
    }

    func testAWordIsKeptOnceWhateverItsCase() {
        let phrases = ComposerDictationWords.phrases(providerWords: ["Tmux", "todo"])

        XCTAssertEqual(phrases.filter { $0.lowercased() == "tmux" }, ["Tmux"])
        XCTAssertEqual(phrases.filter { $0.lowercased() == "todo" }, ["todo"])
    }

    func testTheListStopsAtTheLimitAndDropsSingleLetters() {
        let many = (0..<300).map { "word\($0)" } + ["x"]

        let phrases = ComposerDictationWords.phrases(providerWords: many)

        XCTAssertEqual(phrases.count, ComposerDictationWords.limit)
        XCTAssertFalse(phrases.contains("x"))
        XCTAssertFalse(phrases.contains("tmux"), "the user's own words fill the list first")
    }

    func testTheVocabularyHandsItsProviderWordsToDictation() {
        let vocabulary = ComposerVocabulary(
            learn: { _ in }, unlearn: { _ in }, hasLearned: { _ in true }, defaults: nil
        )
        let words = TmuxComposerWords(vocabulary: vocabulary)
        words.setFileWords(["kustomize"], serverID: UUID())

        XCTAssertEqual(ComposerDictationWords.current.first, "kustomize")
    }
}
