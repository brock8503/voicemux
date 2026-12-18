import XCTest
@testable import VoiceMux

/// A download cut off by quitting the app comes back as a download that didn't finish, so Settings offers Download
/// Again and Delete instead of a ticked model dictation can't use.
@MainActor
final class ComposerSpeechModelStartupTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private let suite = "ComposerSpeechModelStartupTests"

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    func testAPickedModelWithoutFilesStartsAsFailed() {
        defaults.set(ComposerSpeechModel.cohereNano.rawValue, forKey: ComposerSpeechModel.defaultsKey)
        let downloads = ComposerSpeechModelDownloads(root: root, defaults: defaults)
        XCTAssertEqual(downloads.status(of: .cohereNano), .failed)
        XCTAssertEqual(downloads.status(of: .parakeetRealtime), .absent)
    }

    func testAnUnpickedModelWithPartFilesStartsAsFailed() throws {
        let directory = try XCTUnwrap(ComposerSpeechModelFiles.directory(for: .parakeetRealtime, under: root))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("part".utf8).write(to: directory.appendingPathComponent("part.bin"))
        let downloads = ComposerSpeechModelDownloads(root: root, defaults: defaults)
        XCTAssertEqual(downloads.status(of: .parakeetRealtime), .failed)
        XCTAssertEqual(downloads.status(of: .cohereNano), .absent)
    }

    func testAnUnpickedModelWithoutFilesStaysAbsent() {
        defaults.set(ComposerSpeechModel.appleWithWords.rawValue, forKey: ComposerSpeechModel.defaultsKey)
        let downloads = ComposerSpeechModelDownloads(root: root, defaults: defaults)
        XCTAssertEqual(downloads.status(of: .cohereNano), .absent)
        XCTAssertEqual(downloads.status(of: .parakeetRealtime), .absent)
    }
}
