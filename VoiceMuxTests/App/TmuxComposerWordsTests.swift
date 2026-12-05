import XCTest
@testable import VoiceMux

/// A server's tmux config gives the composers' spell checker its words, its aliases' and its collections' names.
@MainActor
final class TmuxComposerWordsTests: XCTestCase {
    private let config = TmuxVoiceMuxConfig.parse([
        "@voicemux-words": "argocd zellij",
        "@voicemux-alias-roll-out": #"label="Roll kustomize" send="kubectl rollout{Enter}""#,
        "@voicemux-collection-kube": #"title="Kubeops, daily" items="@roll-out""#,
    ])

    func testTheConfigsWordsAndNames() {
        XCTAssertEqual(config.problems, [])
        let words = Set(TmuxComposerWords.words(in: config))
        XCTAssertEqual(
            words,
            ["argocd", "zellij", "roll-out", "roll", "out", "Roll", "kustomize", "kube", "Kubeops", "daily"]
        )
    }

    func testTheVocabularyLearnsEachServersWordsAndForgetsAServer() {
        var learned: [String] = []
        var unlearned: [String] = []
        let vocabulary = ComposerVocabulary(
            learn: { learned.append($0) }, unlearn: { unlearned.append($0) }, hasLearned: { _ in false },
            defaults: nil
        )
        let provider = TmuxComposerWords(vocabulary: vocabulary)
        let serverA = UUID()
        let serverB = UUID()

        provider.setConfig(config, serverID: serverA)
        provider.setFileWords(["helmfile"], serverID: serverB)
        XCTAssertTrue(Set(learned).isSuperset(of: ["argocd", "kustomize", "Kubeops", "helmfile"]))
        XCTAssertTrue(Set(provider.composerWords).isSuperset(of: ["argocd", "helmfile"]))

        provider.setConfig(nil, serverID: serverA)
        XCTAssertEqual(provider.composerWords, ["helmfile"])
        XCTAssertTrue(Set(unlearned).isSuperset(of: ["argocd", "kustomize", "Kubeops"]), "server A's words stayed learned")
        XCTAssertFalse(unlearned.contains("helmfile"))
        provider.setFileWords([], serverID: serverB)
        XCTAssertEqual(provider.composerWords, [])
    }
}
