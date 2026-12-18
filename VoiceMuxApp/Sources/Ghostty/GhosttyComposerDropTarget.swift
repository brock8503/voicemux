import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// What a drop on the terminal attaches: files, pictures and videos, the first `limit` in the order dropped. Text
/// and links are not attachments: the composer's field takes them where they land, as a paste.
enum GhosttyComposerDropItems {
    static let limit = 10

    struct Plan {
        let attachments: [NSItemProvider]
        /// Attachments past the limit.
        let leftOut: Int
    }

    static func isAttachment(_ provider: NSItemProvider) -> Bool {
        fileType(of: provider) != nil
    }

    /// The type the item is loaded as: its first that is neither text nor a link, or for a named text file (Files
    /// names what it drags; a selection of text has no name) its first.
    static func fileType(of provider: NSItemProvider) -> UTType? {
        let types = provider.registeredContentTypes
        if let type = types.first(where: { !isTextOrLink($0) }) { return type }
        guard let name = provider.suggestedName, !(name as NSString).pathExtension.isEmpty else { return nil }
        return types.first
    }

    static func plan(_ providers: [NSItemProvider]) -> Plan {
        let attachments = providers.filter(isAttachment)
        return Plan(attachments: Array(attachments.prefix(limit)), leftOut: max(0, attachments.count - limit))
    }

    static func limitNotice(leftOut: Int) -> String? {
        leftOut > 0 ? "Added the first \(limit). Drop the rest after." : nil
    }

    private static func isTextOrLink(_ type: UTType) -> Bool {
        type.conforms(to: .text) || type.conforms(to: .url)
    }

    /// Where dropped files are copied, as the system's copy goes once loaded.
    private static var dropsFolder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("VoiceMuxDrops", isDirectory: true)
    }

    /// When this launch began, as near as a drop can tell: copies are made only by drops, so any made before the
    /// first one of this launch are from an earlier one.
    static let launchedAt = Date()

    /// Removes the copies of earlier launches. A draft holds only a bookmark to its copy and lives as long as
    /// the app does, so a copy from this launch stays however old it is.
    static func sweepEarlierLaunchDrops(launchedAt: Date = Self.launchedAt) {
        let files = FileManager.default
        let folders = (try? files.contentsOfDirectory(
            at: dropsFolder, includingPropertiesForKeys: [.creationDateKey]
        )) ?? []
        for folder in folders {
            let created = (try? folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            if created < launchedAt { try? files.removeItem(at: folder) }
        }
    }

    /// A copy of the dropped item's file, under its own name, or nil if it couldn't be loaded.
    @MainActor
    static func loadFile(_ provider: NSItemProvider) async -> URL? {
        guard let type = fileType(of: provider) else { return nil }
        let name = provider.suggestedName
        return await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(for: type, openInPlace: false) { @Sendable url, _, _ in
                // The system's copy goes when this returns.
                continuation.resume(returning: url.flatMap { copy($0, named: name, type: type) })
            }
        }
    }

    /// Loads each dropped item and adds them to the draft as files picked with + and Files are. Returns how many
    /// couldn't be added.
    @MainActor
    static func attach(
        _ providers: [NSItemProvider],
        to composer: GhosttyComposerModel,
        preparing transferService: any GhosttyAttachmentTransferService
    ) async -> Int {
        var urls: [URL] = []
        for provider in providers {
            if let url = await loadFile(provider) { urls.append(url) }
        }
        guard !urls.isEmpty,
              (try? await composer.addSecurityScopedFiles(urls, preparing: transferService)) == true else {
            return providers.count
        }
        return providers.count - urls.count
    }

    private static func copy(_ url: URL, named name: String?, type: UTType) -> URL? {
        var filename = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if filename.isEmpty { filename = url.lastPathComponent }
        if (filename as NSString).pathExtension.isEmpty, let suffix = type.preferredFilenameExtension {
            filename += ".\(suffix)"
        }
        let folder = dropsFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let target = folder.appendingPathComponent(filename.replacingOccurrences(of: "/", with: "_"))
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: target)
            return target
        } catch {
            return nil
        }
    }
}

/// Takes a drop of files, pictures or videos anywhere on the terminal; anything else isn't offered here. Nothing
/// marks the terminal while files hover (user, 2026-12-18): the drop opens the composer with them attached.
struct GhosttyComposerDropDelegate: DropDelegate {
    let onDrop: ([NSItemProvider]) -> Bool

    func validateDrop(info: DropInfo) -> Bool {
        info.itemProviders(for: [.item]).contains(where: GhosttyComposerDropItems.isAttachment)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .copy)
    }

    func performDrop(info: DropInfo) -> Bool {
        onDrop(info.itemProviders(for: [.item]))
    }
}

extension GhosttySurfaceScreen {
    func acceptingComposerDrops(_ content: some View) -> some View {
        content.onDrop(of: [.item], delegate: GhosttyComposerDropDelegate { handleComposerDrop($0) })
#if DEBUG
            .task { await dropDebugItems() }
#endif
    }

    /// A drop does what picking the same files with + and Files would: the composer opens if it was closed, and
    /// the files join the draft in the order dropped, a picture shown as one. Allowed while dictating; only text
    /// would be rewritten by it.
    @discardableResult
    func handleComposerDrop(_ providers: [NSItemProvider]) -> Bool {
        let plan = GhosttyComposerDropItems.plan(providers)
        guard !plan.attachments.isEmpty else { return false }
        VoiceMuxLog.info(.ui, "composer.dropped", ["count": plan.attachments.count, "leftOut": plan.leftOut])
        if !composer.isPresented { openComposer() }
        if let notice = GhosttyComposerDropItems.limitNotice(leftOut: plan.leftOut) {
            VoiceMuxToastQueue.shared.post(.warning, notice)
        }
        Task { @MainActor in
            GhosttyComposerDropItems.sweepEarlierLaunchDrops()
            let missing = await GhosttyComposerDropItems.attach(
                plan.attachments, to: composer, preparing: attachmentTransferServiceFactory()
            )
            if missing > 0 {
                let message = missing == 1 ? "Couldn’t add the file." : "Couldn’t add \(missing) files."
                VoiceMuxToastQueue.shared.post(.error, message)
            }
        }
        return true
    }
}

#if DEBUG
extension GhosttyComposerDropItems {
    /// UI tests: how long after the terminal opens the debug items drop.
    static let debugDropDelay: Duration = .seconds(1.5)
}

extension GhosttySurfaceScreen {
    /// UI tests: `VOICEMUX_DEBUG_COMPOSER_DROP` = N drops N pictures and a line of text on the terminal a moment
    /// after it opens, as a drag from another app would; XCUITest can't drag between apps.
    fileprivate func dropDebugItems() async {
        guard let count = Int(VoiceMuxProcessEnvironment.current["VOICEMUX_DEBUG_COMPOSER_DROP"] ?? ""),
              count > 0,
              (try? await Task.sleep(for: GhosttyComposerDropItems.debugDropDelay)) != nil else { return }
        let colors: [UIColor] = [.systemRed, .systemBlue, .systemGreen, .systemOrange, .systemPurple]
        var providers = (0..<count).map { index in
            let png = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 90)).pngData { context in
                colors[index % colors.count].setFill()
                context.fill(CGRect(x: 0, y: 0, width: 120, height: 90))
            }
            let provider = NSItemProvider(item: png as NSData, typeIdentifier: UTType.png.identifier)
            provider.suggestedName = "Dropped \(index + 1)"
            return provider
        }
        providers.insert(NSItemProvider(object: "a line of text" as NSString), at: 0)
        handleComposerDrop(providers)
    }
}
#endif
