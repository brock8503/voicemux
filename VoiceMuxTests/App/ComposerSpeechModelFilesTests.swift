import XCTest
@testable import VoiceMux

/// A downloaded model counts as ready only with every file dictation loads.
final class ComposerSpeechModelFilesTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    func testNanoIsReadyOnlyWithEveryRequiredFile() throws {
        XCTAssertFalse(ComposerSpeechModelFiles.isReady(.cohereNano, under: root))
        let directory = try XCTUnwrap(ComposerSpeechModelFiles.directory(for: .cohereNano, under: root))
        let required = ComposerSpeechModelFiles.requiredFiles(for: .cohereNano)
        XCTAssertFalse(required.isEmpty)
        for name in required.dropLast() {
            try FileManager.default.createDirectory(
                at: directory.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        XCTAssertFalse(ComposerSpeechModelFiles.isReady(.cohereNano, under: root))
        try FileManager.default.createDirectory(
            at: directory.appendingPathComponent(try XCTUnwrap(required.last)), withIntermediateDirectories: true)
        XCTAssertFalse(ComposerSpeechModelFiles.isReady(.cohereNano, under: root), "ready before it was verified")
        let marker = directory.appendingPathComponent(ComposerSpeechModelFiles.verifiedMarker)
        try Data("another-commit".utf8).write(to: marker)
        XCTAssertFalse(ComposerSpeechModelFiles.isReady(.cohereNano, under: root), "verified at another commit")
        try Data(ComposerSpeechModelManifest.cohereNano.revision.utf8).write(to: marker)
        XCTAssertTrue(ComposerSpeechModelFiles.isReady(.cohereNano, under: root))
    }

    func testAManifestMatchesOnlyTheExactBytes() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let bytes = Data("vocab".utf8)
        try bytes.write(to: root.appendingPathComponent("vocab.json"))
        let sha = "1ae6b8d5d7d8f1d2b8b7f3b4b3f5c0d8a1f8d7c8e6b0a0e2f3d4c5b6a7980112"
        let wrong = ComposerSpeechModelManifest(repo: "r", revision: "c", files: [
            .init(path: "vocab.json", size: Int64(bytes.count), sha256: sha)
        ])
        XCTAssertFalse(wrong.matches(root), "a wrong hash matched")
        let right = ComposerSpeechModelManifest(repo: "r", revision: "c", files: [
            .init(
                path: "vocab.json", size: Int64(bytes.count),
                sha256: "273e2549599ddf859b4c24385dfb4dcc23e8e66994c2c176b90c602f77a795c0"
            )
        ])
        XCTAssertTrue(right.matches(root), "the right bytes didn't match")
        let cut = ComposerSpeechModelManifest(repo: "r", revision: "c", files: [
            .init(path: "vocab.json", size: Int64(bytes.count + 1), sha256: sha)
        ])
        XCTAssertFalse(cut.matches(root), "a file of the wrong size matched")
    }

    func testAMismatchedDownloadIsRemovedAndNotReady() async throws {
        let directory = try XCTUnwrap(ComposerSpeechModelFiles.directory(for: .cohereNano, under: root))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not the vocabulary".utf8).write(to: directory.appendingPathComponent("vocab.json"))
        let verified = await ComposerSpeechModelFiles.verify(.cohereNano, under: root)
        XCTAssertFalse(verified)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path), "the bad download is still there")
        XCTAssertFalse(ComposerSpeechModelFiles.isReady(.cohereNano, under: root))
    }

    func testAppleModelsNeedNoFiles() {
        XCTAssertNil(ComposerSpeechModelFiles.directory(for: .apple, under: root))
        XCTAssertTrue(ComposerSpeechModelFiles.isReady(.appleWithWords, under: root))
    }
}

/// Deleting the picked model's download puts the pick back on Apple's.
@MainActor
final class ComposerSpeechModelDeleteTests: XCTestCase {
    func testDeletingThePickedModelPicksApple() throws {
        let suite = "ComposerSpeechModelDeleteTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defaults.set(ComposerSpeechModel.cohereNano.rawValue, forKey: ComposerSpeechModel.defaultsKey)
        let downloads = ComposerSpeechModelDownloads(root: root, defaults: defaults)
        downloads.delete(.cohereNano)
        XCTAssertEqual(ComposerSpeechModel.current(in: defaults), .apple)
        XCTAssertEqual(downloads.status(of: .cohereNano), .absent)
    }

    func testDeletingAnotherModelKeepsThePick() throws {
        let suite = "ComposerSpeechModelDeleteTests.keep"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(ComposerSpeechModel.appleWithWords.rawValue, forKey: ComposerSpeechModel.defaultsKey)
        let downloads = ComposerSpeechModelDownloads(
            root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), defaults: defaults
        )
        downloads.delete(.cohereNano)
        XCTAssertEqual(ComposerSpeechModel.current(in: defaults), .appleWithWords)
    }
}
