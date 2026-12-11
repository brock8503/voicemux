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

    /// The built-in words a launch taught are remembered by their list: a later launch with the same list checks
    /// one of them rather than asking the checker about each, which re-opened its user dictionary for every word
    /// (300 ms on the main thread before Home was drawn). A checker that lost them (its dictionary reset) gets the
    /// whole list again, and so does a changed list.
    func testALaunchWithTheSameBuiltInWordsDoesNotCheckEachOne() throws {
        let suite = "ComposerSpellingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var known: Set<String> = []
        var checks = 0
        var learned = 0
        func vocabulary() -> ComposerVocabulary {
            ComposerVocabulary(
                learn: { known.insert($0); learned += 1 }, unlearn: { known.remove($0) },
                hasLearned: { checks += 1; return known.contains($0) }, defaults: defaults
            )
        }

        vocabulary().refresh()
        XCTAssertEqual(checks, ShellWordList.words.count)
        XCTAssertEqual(learned, ShellWordList.words.count)

        checks = 0
        learned = 0
        let second = vocabulary()
        second.refresh()
        XCTAssertLessThanOrEqual(checks, 1, "a launch with the same built-in words checked each one")
        XCTAssertEqual(learned, 0)
        XCTAssertEqual(second.taughtWords, ShellWordList.words, "the remembered words weren't counted as taught")

        // The checker's dictionary was reset: the next launch teaches them all again.
        known = []
        checks = 0
        vocabulary().refresh()
        XCTAssertEqual(known, ShellWordList.words)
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

    /// The draft is set from outside the field (dictation fills it, a send clears it) in SwiftUI's view update,
    /// where publishing isn't allowed: the spelling model hears of it on the next main-loop turn, and judges the
    /// field's text as it is by then, so a second change made meanwhile isn't judged from stale text.
    func testAnOutsideChangeReachesSpellingAfterTheViewUpdate() async {
        let checker = ComposerSpellChecker(vocabulary: ComposerVocabulary(), language: "en_US")
        let spelling = ComposerSpellingModel(checker: checker, publishesFlaggedWords: true)
        var changes = 0
        var published: [[String]] = []
        let willChange = spelling.objectWillChange.sink { changes += 1 }
        let flagged = spelling.$flaggedWords.dropFirst().sink { published.append($0) }
        defer { willChange.cancel(); flagged.cancel() }
        let field = GhosttyComposerUITextView()

        field.text = "please refacter the scrol anchor"
        field.tellSpellingOfReplacedText(spelling)
        XCTAssertEqual(changes, 0, "dictation's draft published spelling inside the view update")
        await nextMainLoopTurn()
        XCTAssertEqual(spelling.flaggedWords, ["refacter", "scrol"])

        changes = 0
        field.text = ""
        field.tellSpellingOfReplacedText(spelling)
        XCTAssertEqual(changes, 0, "a send's cleared draft published spelling inside the view update")
        await nextMainLoopTurn()
        XCTAssertEqual(spelling.flaggedWords, [])

        published = []
        field.text = "the scrol anchor"
        field.tellSpellingOfReplacedText(spelling)
        field.text = "the scroll anchor"
        field.tellSpellingOfReplacedText(spelling)
        await nextMainLoopTurn()
        XCTAssertEqual(spelling.flaggedWords, [])
        XCTAssertFalse(published.contains(["scrol"]), "judged the text an earlier change left")
    }

    private func nextMainLoopTurn() async {
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
    }

    func testGuessesOfferTheRightWord() throws {
        let checker = ComposerSpellChecker(vocabulary: ComposerVocabulary(), language: "en_US")
        let text = "please refacter it"
        let miss = try XCTUnwrap(checker.misspellings(in: text).first)
        XCTAssertEqual(miss.range, NSRange(location: 7, length: 8))
        let guesses = checker.guesses(for: miss, in: text)
        XCTAssertTrue(guesses.contains("refactor"), "\(guesses)")
        XCTAssertLessThanOrEqual(guesses.count, ComposerSpellChecker.maximumGuesses)
    }

    /// The bar is the keyboard's width whatever it holds: the typed word and two guesses fill it, more scroll
    /// sideways.
    func testTheSuggestionBarScrollsRatherThanGrowing() {
        let bar = ComposerSuggestionBar(identifier: "bar")
        bar.frame = CGRect(x: 0, y: 0, width: 402, height: ComposerSuggestionBar.height)
        bar.show(["the", "ten"], for: "teh", identifier: "bar") { _ in }
        bar.layoutIfNeeded()
        XCTAssertFalse(bar.scrollsSideways)
        XCTAssertEqual(bar.frame.width, 402)

        bar.show(["the", "ten", "tea", "tbh", "yeh", "meh", "tech", "eh"], for: "teh", identifier: "bar") { _ in }
        bar.layoutIfNeeded()
        XCTAssertTrue(bar.scrollsSideways)
        XCTAssertEqual(bar.frame.width, 402, "the bar grew")
    }

    /// The word as typed comes first, in quotes, then the guesses; picking it hands back the word itself.
    func testTheTypedWordComesFirstInQuotes() throws {
        let bar = ComposerSuggestionBar(identifier: "bar")
        bar.frame = CGRect(x: 0, y: 0, width: 402, height: ComposerSuggestionBar.height)
        var picked: [String] = []
        bar.show(["the", "ten"], for: "teh", identifier: "bar") { picked.append($0) }
        bar.layoutIfNeeded()
        let buttons = Self.buttons(in: bar).sorted { $0.convert($0.bounds, to: bar).minX < $1.convert($1.bounds, to: bar).minX }
        XCTAssertEqual(buttons.map(\.accessibilityIdentifier), ["bar.keep", "bar.guess.0", "bar.guess.1"])
        XCTAssertEqual(buttons.first?.configuration?.title, "\u{201C}teh\u{201D}")
        XCTAssertEqual(buttons.first?.accessibilityLabel, "Keep teh")
        try XCTUnwrap(buttons.first).sendActions(for: .primaryActionTriggered)
        try XCTUnwrap(buttons.last).sendActions(for: .primaryActionTriggered)
        XCTAssertEqual(picked, ["teh", "ten"])
    }

    /// A capsule floating on the keyboard: in from the screen's sides, a gap between it and the keys.
    func testTheBarIsACapsuleAboveTheKeyboard() {
        let bar = ComposerSuggestionBar(identifier: "bar")
        bar.frame = CGRect(x: 0, y: 0, width: 402, height: ComposerSuggestionBar.height)
        bar.layoutIfNeeded()
        XCTAssertEqual(bar.capsuleFrame, CGRect(x: 10, y: 2, width: 382, height: 46))
        XCTAssertEqual(ComposerSuggestionBar.height - bar.capsuleFrame.maxY, 10, "the gap above the keyboard")
        XCTAssertFalse(bar.point(inside: CGPoint(x: 5, y: 20), with: nil), "the margin beside the capsule")
        XCTAssertTrue(bar.point(inside: CGPoint(x: 200, y: 20), with: nil))
        bar.show(["the", "ten"], for: "teh", identifier: "bar") { _ in }
        bar.layoutIfNeeded()
        for button in Self.buttons(in: bar) {
            let frame = button.convert(button.bounds, to: bar)
            XCTAssertTrue(bar.capsuleFrame.contains(frame), "\(button.accessibilityIdentifier ?? "") at \(frame)")
            XCTAssertGreaterThan(frame.width, 100, "\(button.accessibilityIdentifier ?? "") at \(frame)")
        }
    }

    /// On its side the phone has little height above the keyboard for the composer, so the capsule slims and
    /// comes closer to the keys; standing again, it takes its full height back.
    func testTheBarSlimsOnAPhoneOnItsSide() {
        let bar = ComposerSuggestionBar(identifier: "bar")
        bar.traitOverrides.verticalSizeClass = .compact
        bar.updateTraitsIfNeeded()
        bar.frame = CGRect(x: 0, y: 0, width: 874, height: ComposerSuggestionBar.compact.height)
        bar.layoutIfNeeded()
        XCTAssertEqual(bar.size, ComposerSuggestionBar.compact)
        XCTAssertLessThanOrEqual(ComposerSuggestionBar.compact.height, 40, "taller than the composer leaves room for")
        XCTAssertEqual(bar.capsuleFrame.height, 36)
        XCTAssertEqual(bar.constraints.first { $0.firstAttribute == .height }?.constant, ComposerSuggestionBar.compact.height)

        bar.traitOverrides.verticalSizeClass = .regular
        bar.updateTraitsIfNeeded()
        XCTAssertEqual(bar.size, ComposerSuggestionBar.regular)
        XCTAssertEqual(bar.constraints.first { $0.firstAttribute == .height }?.constant, ComposerSuggestionBar.height)
    }

    /// iOS sizes the keyboard, and SwiftUI's inset with it, from the accessory's frame as it becomes the accessory:
    /// the row has its size for the composer's screen by then, not the standing size it is made with and takes only
    /// once on a screen. Made on a phone on its side, a 58 pt frame left the composer 17 pt above the 39 pt row.
    func testTheRowHasItsScreensSizeAsItBecomesTheAccessory() {
        for (sizeClass, expected) in [(UIUserInterfaceSizeClass.compact, ComposerSuggestionBar.compact),
                                      (.regular, ComposerSuggestionBar.regular)] {
            let textView = GhosttyComposerUITextView()
            textView.traitOverrides.verticalSizeClass = sizeClass
            textView.updateTraitsIfNeeded()
            let choices = ComposerSpellingModel.Choices(
                misspelling: ComposerMisspelling(range: NSRange(location: 0, length: 3), word: "teh"),
                guesses: ["the", "ten"]
            )
            textView.showSuggestions(choices, identifier: "bar") { _ in }
            let bar = try? XCTUnwrap(textView.inputAccessoryView as? ComposerSuggestionBar)
            XCTAssertEqual(bar?.frame.height, expected.height, "\(sizeClass.rawValue)")
            XCTAssertEqual(bar?.constraints.first { $0.firstAttribute == .height }?.constant, expected.height)
        }
    }

    /// Turning with the row up: the frame follows the constraint both ways, so iOS measures the row it shows.
    func testTurningWithTheRowUpResizesItsFrame() {
        let bar = ComposerSuggestionBar(identifier: "bar")
        bar.traitOverrides.verticalSizeClass = .compact
        bar.updateTraitsIfNeeded()
        bar.fitToScreen()
        XCTAssertEqual(bar.frame.height, ComposerSuggestionBar.compact.height)
        bar.traitOverrides.verticalSizeClass = .regular
        bar.updateTraitsIfNeeded()
        XCTAssertEqual(bar.frame.height, ComposerSuggestionBar.regular.height)
    }

    /// The composer stands on SwiftUI's keyboard inset; where the inset leaves the row out, it still rises by what
    /// the row reaches above the inset, and never more than the row is tall.
    @MainActor
    func testTheComposerRisesByWhatTheInsetLeavesOutOfTheRow() {
        let shortfall = ComposerSuggestionBarPlacement.shortfall
        XCTAssertEqual(shortfall(nil, 58, 600), 0, "no row")
        XCTAssertEqual(shortfall(567, 58, 567), 0, "the inset counts the row")
        XCTAssertEqual(shortfall(567, 58, 567.3), 0, "a rounding")
        XCTAssertEqual(shortfall(567, 58, 625), 58, "the inset is the keys alone")
        XCTAssertEqual(shortfall(567, 58, 700), 58, "never more than the row")
        XCTAssertEqual(shortfall(700, 58, 600), 0, "the row on its way down")
    }

    /// The capsule is part of the keyboard: the keyboard's background colour, dark or light as the keyboard is, not
    /// glass tinted by the terminal behind it.
    func testTheCapsuleTakesTheKeyboardsBackgroundColour() throws {
        let bar = ComposerSuggestionBar(identifier: "bar")
        bar.frame = CGRect(x: 0, y: 0, width: 402, height: ComposerSuggestionBar.height)
        bar.show(["the"], for: "teh", identifier: "bar") { _ in }
        bar.layoutIfNeeded()
        XCTAssertFalse(Self.views(in: bar).contains { $0 is UIVisualEffectView }, "glass or blur")
        for (appearance, hex) in [(UIKeyboardAppearance.dark, "222327"), (.light, "DDE0E5")] {
            bar.matchKeyboard(appearance, style: .unspecified)
            bar.updateTraitsIfNeeded()
            let fills = Self.views(in: bar).compactMap { $0.backgroundColor?.resolvedColor(with: bar.traitCollection) }
            XCTAssertTrue(fills.map(Self.hex).contains(hex), "\(appearance.rawValue): \(fills.map(Self.hex))")
        }
        bar.matchKeyboard(.default, style: .dark)
        XCTAssertEqual(bar.overrideUserInterfaceStyle, .dark, "the default keyboard follows the text view")
    }

    private static func views(in view: UIView) -> [UIView] {
        view.subviews + view.subviews.flatMap(views(in:))
    }

    private static func hex(_ color: UIColor) -> String {
        var (red, green, blue, alpha): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return String(format: "%02X%02X%02X", Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
    }

    private static func buttons(in view: UIView) -> [UIButton] {
        view.subviews.flatMap { ($0 as? UIButton).map { [$0] } ?? buttons(in: $0) }
    }
}
