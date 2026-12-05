import UIKit
import XCTest
@testable import VoiceMux

/// The composers' spell checking: the shell words the checker learns, the providers that add more, and the
/// text settings that underline without rewriting.
@MainActor
final class ComposerSpellingTests: XCTestCase {
    private final class Provider: ComposerWordListProvider {
        var composerWords: [String]
        init(_ words: [String]) { composerWords = words }
    }

    func testTheBuiltInListHasTheClassicShellWords() {
        for word in ["ls", "cd", "grep", "rg", "git", "tmux", "ssh", "sudo", "chmod", "kubectl", "npm", "brew",
                     "xcodebuild"] {
            XCTAssertTrue(ShellWordList.words.contains(word), word)
        }
        XCTAssertTrue(ShellWordList.words.contains("rf"), "-rf is learned as rf")
        XCTAssertTrue(ShellWordList.words.contains("force-with-lease"))
        XCTAssertFalse(ShellWordList.words.contains { $0.hasPrefix("-") || $0.contains(" ") || $0.isEmpty })
    }

    func testAWordIsNormalizedAsTheCheckerSeesIt() {
        XCTAssertEqual(ShellWordList.normalized("  --dry-run "), "dry-run")
        XCTAssertEqual(ShellWordList.normalized("-la"), "la")
        XCTAssertNil(ShellWordList.normalized("--"))
        XCTAssertNil(ShellWordList.normalized("two words"))
        XCTAssertNil(ShellWordList.normalized("   "))
    }

    /// Each word is taught once, words the checker already knows aren't taught again, and a provider's words
    /// join the list.
    func testTheVocabularyTeachesEachWordOnceWithTheProvidersWords() {
        var learned: [String] = []
        let vocabulary = ComposerVocabulary(learn: { learned.append($0) }, hasLearned: { $0 == "git" }, defaults: nil)
        vocabulary.refresh()
        XCTAssertTrue(learned.contains("grep"))
        XCTAssertFalse(learned.contains("git"), "taught a word the checker already had")
        XCTAssertEqual(Set(learned).count, learned.count, "taught a word twice")

        let count = learned.count
        vocabulary.refresh()
        XCTAssertEqual(learned.count, count, "a second refresh taught the list again")

        let provider = Provider(["deployctl", " --canary ", "two words"])
        vocabulary.register(provider)
        XCTAssertEqual(Array(learned.dropFirst(count)).sorted(), ["canary", "deployctl"])

        provider.composerWords.append("stagingdb")
        vocabulary.refresh()
        XCTAssertEqual(learned.last, "stagingdb")
        XCTAssertTrue(vocabulary.taughtWords.isSuperset(of: ShellWordList.words))
    }

    /// A provider word the vocabulary taught is unlearned when no provider supplies it any more, even in a
    /// later run, while built-in words, words the checker knew already, and words not yet supplied in this run
    /// stay.
    func testWordsAProviderNoLongerSuppliesAreUnlearned() throws {
        let suite = "ComposerSpellingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var known: Set<String> = ["mywordz"]
        var unlearned: [String] = []
        func vocabulary() -> ComposerVocabulary {
            ComposerVocabulary(
                learn: { known.insert($0) }, unlearn: { known.remove($0); unlearned.append($0) },
                hasLearned: { known.contains($0) }, defaults: defaults
            )
        }

        let first = vocabulary()
        let serverA = Provider(["argocd", "helmfile", "grep", "mywordz"])
        let serverB = Provider(["helmfile"])
        first.register(serverA)
        first.register(serverB)
        XCTAssertEqual(first.providerLearnedWords, ["argocd", "helmfile"])

        // Server A goes: argocd is unlearned; helmfile stays (B still has it), as do grep and mywordz.
        serverA.composerWords = []
        first.refresh()
        XCTAssertEqual(unlearned, ["argocd"])
        XCTAssertFalse(known.contains("argocd"))
        XCTAssertTrue(known.isSuperset(of: ["helmfile", "grep", "mywordz"]))

        // A later run: before B has loaded its words nothing goes; once B opts out, helmfile does.
        let second = vocabulary()
        let laterB = Provider([])
        second.register(laterB)
        XCTAssertEqual(unlearned, ["argocd"])
        laterB.composerWords = ["helmfile"]
        second.refresh()
        laterB.composerWords = []
        second.refresh()
        XCTAssertEqual(unlearned, ["argocd", "helmfile"])
        XCTAssertEqual(second.providerLearnedWords, [])
        XCTAssertTrue(known.isSuperset(of: ["grep", "mywordz"]))

        // Supplied again, it is taught again.
        laterB.composerWords = ["helmfile"]
        second.refresh()
        XCTAssertTrue(known.contains("helmfile"))
    }

    /// With the list taught, iOS's own checker, the one behind the red underline, passes shell words and still
    /// catches a misspelling.
    func testTheSystemCheckerPassesTaughtShellWords() {
        ComposerVocabulary().refresh()
        let checker = UITextChecker()
        let text = "kubectl rg xcodebuild grep tmux"
        let range = checker.rangeOfMisspelledWord(
            in: text, range: NSRange(location: 0, length: (text as NSString).length),
            startingAt: 0, wrap: false, language: "en_US"
        )
        XCTAssertEqual(range.location, NSNotFound, "flagged \((text as NSString).substring(with: range))")

        let typo = "plese run the tests"
        let miss = checker.rangeOfMisspelledWord(
            in: typo, range: NSRange(location: 0, length: (typo as NSString).length),
            startingAt: 0, wrap: false, language: "en_US"
        )
        XCTAssertEqual(miss.location, 0, "didn't catch the misspelling")
    }

    /// Nothing rewrites what is typed, and iOS's own checker is off: its suggestion bar would make the keyboard
    /// taller in the composer than in the terminal.
    func testTheComposerTraitsRewriteNothingAndLeaveTheSystemCheckerOff() {
        let textView = UITextView()
        ComposerSpellCheckingTraits.apply(to: textView)
        XCTAssertEqual(textView.spellCheckingType, .no)
        XCTAssertEqual(textView.autocorrectionType, .no)
        XCTAssertEqual(textView.smartQuotesType, .no)
        XCTAssertEqual(textView.smartDashesType, .no)
        XCTAssertEqual(textView.smartInsertDeleteType, .no)
    }

    /// Only plain words are checked: flags, paths, variables, file names, capitals and camel case are shell.
    func testOnlyPlainWordsAreChecked() {
        let text = "please (refacter), the --scrol ./scrol/x $SCROL SCROL fooBar a.txt `scrol` v2 don't" as NSString
        let words = ComposerSpellChecker.checkableWords(in: text).map { text.substring(with: $0) }
        XCTAssertEqual(words, ["please", "refacter", "the", "don't"])
    }

    func testMisspellingsSkipShellWordsAndTheWordBeingTyped() {
        let checker = ComposerSpellChecker(vocabulary: ComposerVocabulary(), language: "en_US")
        let text = "please refacter the scrol anchor, then run grep kubectl and rg"
        XCTAssertEqual(checker.misspellings(in: text).map(\.word), ["refacter", "scrol"])

        let typing = "run the scrol"
        XCTAssertEqual(checker.misspellings(in: typing, typingAt: (typing as NSString).length), [],
                       "flagged the word still being typed")
        XCTAssertEqual(checker.misspellings(in: typing).map(\.word), ["scrol"])
    }

    func testGuessesOfferTheRightWord() {
        let checker = ComposerSpellChecker(vocabulary: ComposerVocabulary(), language: "en_US")
        let text = "please refacter it"
        let miss = try! XCTUnwrap(checker.misspellings(in: text).first)
        XCTAssertEqual(miss.range, NSRange(location: 7, length: 8))
        let guesses = checker.guesses(for: miss, in: text)
        XCTAssertTrue(guesses.contains("refactor"), "\(guesses)")
        XCTAssertLessThanOrEqual(guesses.count, ComposerSpellChecker.maximumGuesses)
    }

    /// The bar is the keyboard's width whatever it holds: three fill it, more scroll sideways.
    func testTheSuggestionBarScrollsRatherThanGrowing() {
        let bar = ComposerSuggestionBar(identifier: "bar")
        bar.frame = CGRect(x: 0, y: 0, width: 402, height: ComposerSuggestionBar.height)
        bar.show(["the", "ten", "tea"], for: "teh", identifier: "bar") { _ in }
        bar.layoutIfNeeded()
        XCTAssertFalse(bar.scrollsSideways)
        XCTAssertEqual(bar.frame.width, 402)

        bar.show(["the", "ten", "tea", "tbh", "yeh", "meh", "tech", "eh"], for: "teh", identifier: "bar") { _ in }
        bar.layoutIfNeeded()
        XCTAssertTrue(bar.scrollsSideways)
        XCTAssertEqual(bar.frame.width, 402, "the bar grew")
    }
}
