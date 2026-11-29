import UIKit
import XCTest
@testable import VoiceMux

/// Imported font files: copied into the store's directory and registered for this process.
final class CustomFontStoreTests: XCTestCase {
    private var directory: URL!
    private var store: CustomFontStore!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        store = CustomFontStore(directory: directory)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func fixture() throws -> URL {
        try XCTUnwrap(Bundle(for: CustomFontStoreTests.self).url(forResource: "TestImport", withExtension: "ttf"))
    }

    func testImportCopiesRegistersAndNamesTheFont() throws {
        let choice = try store.importFont(from: fixture())
        XCTAssertEqual(choice.fileName, "TestImport.ttf")
        XCTAssertEqual(choice.familyName, "VoiceMux Test Import")
        XCTAssertEqual(choice.postScriptName, "VoiceMuxTestImport-Regular")
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent(choice.fileName).path))
        XCTAssertNotNil(UIFont(name: "VoiceMuxTestImport-Regular", size: 12))
    }

    func testImportRejectsANonFontFile() throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).otf")
        try Data("not a font".utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        XCTAssertThrowsError(try store.importFont(from: source)) {
            XCTAssertEqual($0 as? CustomFontStore.Error, .unreadableFont)
        }
    }

    func testImportRejectsOtherExtensions() throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).txt")
        try Data("text".utf8).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        XCTAssertThrowsError(try store.importFont(from: source)) {
            XCTAssertEqual($0 as? CustomFontStore.Error, .unsupportedType)
        }
    }

    func testRegisterAllDropsFontsWhoseFileIsGone() throws {
        let present = try store.importFont(from: fixture())
        let gone = TerminalFontChoice(postScriptName: "Gone-Regular", familyName: "Gone", fileName: "Gone.otf")
        XCTAssertEqual(store.registerAll([present, gone]), [present])
    }

    func testRemoveDeletesTheFile() throws {
        let choice = try store.importFont(from: fixture())
        try store.remove(choice)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(choice.fileName).path))
    }
}
