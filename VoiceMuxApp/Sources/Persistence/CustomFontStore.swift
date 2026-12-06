import CoreText
import Foundation

/// Font files the user imported: copied into one directory and registered for this process,
/// at import and again at every launch.
final class CustomFontStore: @unchecked Sendable {
    enum Error: Swift.Error, Equatable {
        case unreadableFont
        case unsupportedType
    }

    static let supportedExtensions: Set<String> = ["otf", "ttf"]

    /// Application Support/VoiceMux/Fonts.
    static let shared = CustomFontStore(
        directory: ((try? ApplicationStorage.voicemuxRoot())
            ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("Fonts", isDirectory: true)
    )

    private let directory: URL
    private let fileManager = FileManager.default

    init(directory: URL) {
        self.directory = directory
    }

    /// Copies the file in (replacing one of the same name), registers it and names its first face.
    func importFont(from url: URL) throws -> TerminalFontChoice {
        guard Self.supportedExtensions.contains(url.pathExtension.lowercased()) else {
            throw Error.unsupportedType
        }
        guard let descriptor = Self.firstDescriptor(at: url),
              let postScriptName = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String,
              let familyName = CTFontDescriptorCopyAttribute(descriptor, kCTFontFamilyNameAttribute) as? String
        else {
            throw Error.unreadableFont
        }

        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(url.lastPathComponent)
        if fileManager.fileExists(atPath: destination.path) {
            CTFontManagerUnregisterFontsForURL(destination as CFURL, .process, nil)
            try fileManager.removeItem(at: destination)
        }
        try fileManager.copyItem(at: url, to: destination)

        guard Self.register(destination) else {
            try? fileManager.removeItem(at: destination)
            throw Error.unreadableFont
        }
        return TerminalFontChoice(
            postScriptName: postScriptName,
            familyName: familyName,
            fileName: destination.lastPathComponent
        )
    }

    /// Registers each font's file; returns the ones that registered (or already were). Missing files are dropped.
    func registerAll(_ fonts: [TerminalFontChoice]) -> [TerminalFontChoice] {
        fonts.filter { font in
            let url = fileURL(for: font)
            return fileManager.fileExists(atPath: url.path) && Self.register(url)
        }
    }

    /// Unregisters the font and deletes its file.
    func remove(_ font: TerminalFontChoice) throws {
        let url = fileURL(for: font)
        CTFontManagerUnregisterFontsForURL(url as CFURL, .process, nil)
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
    }

    /// Where an imported font's file is kept.
    func fileURL(for font: TerminalFontChoice) -> URL {
        directory.appendingPathComponent(font.fileName)
    }

    private static func firstDescriptor(at url: URL) -> CTFontDescriptor? {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] else {
            return nil
        }
        return descriptors.first
    }

    private static func register(_ url: URL) -> Bool {
        var error: Unmanaged<CFError>?
        if CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) { return true }
        guard let cfError = error?.takeRetainedValue() else { return false }
        // Already registered, by this URL or (a bundled face) by another file with the same name.
        let code = CTFontManagerError(rawValue: CFErrorGetCode(cfError))
        return code == .alreadyRegistered || code == .duplicatedName
    }
}
