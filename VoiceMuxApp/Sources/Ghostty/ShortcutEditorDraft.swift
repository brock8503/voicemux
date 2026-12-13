import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// What the shortcut editor holds while the user edits: loaded from a request, and saved back as a `Shortcut` (nil
/// until it has a title and an action). The view only draws it, so a round trip is testable.
struct ShortcutEditorDraft: Equatable {
    var collection: ShortcutCollectionID
    var title: String
    var hint: String
    var mode: ShortcutEditorMode
    var textValue = ""
    var submitText = true
    var controlValue = "c"
    var keyValue = ShortcutKey.escape
    var keyModifiers: ShortcutModifiers = []

    init(request: ShortcutEditorRequest) {
        let shortcut = request.shortcut
        collection = shortcut?.collection ?? request.defaultCollection
        title = shortcut?.title ?? ""
        hint = shortcut?.hint ?? ""
        switch shortcut?.sequence {
        case .text(let text, let submit):
            mode = .text
            textValue = text
            submitText = submit
        case .control(let text):
            mode = .control
            controlValue = text
        case .key(let key, let modifiers):
            mode = .key
            keyValue = key
            keyModifiers = modifiers
        case .none:
            mode = .text
        }
    }

    var sequence: ShortcutSequence? {
        switch mode {
        case .text:
            let trimmed = textValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return .text(textValue, submit: submitText)

        case .control:
            let trimmed = controlValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard GhosttyModifierState.controlText(for: trimmed) != nil else { return nil }
            return .control(trimmed)

        case .key:
            return .key(keyValue, modifiers: keyModifiers)
        }
    }

    var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && sequence != nil
    }

    /// The action as the palette shows it: text with ⏎ when it sends Enter, ^C, or Ctrl-Opt-Shift-Key.
    var previewText: String {
        switch sequence {
        case .text(let text, let submit):
            return submit ? "\(text)⏎" : text
        case .control(let text):
            return "^\(text.uppercased())"
        case .key(let key, let modifiers):
            let prefix = [
                modifiers.contains(.control) ? "Ctrl" : nil,
                modifiers.contains(.option) ? "Opt" : nil,
                modifiers.contains(.shift) ? "Shift" : nil,
            ].compactMap { $0 }.joined(separator: "-")
            return prefix.isEmpty ? key.displayTitle : "\(prefix)-\(key.displayTitle)"
        case .none:
            return " "
        }
    }

    /// The shortcut to save: the edited one keeps its id, starter, hidden state and, in the same collection, its
    /// place; moved or new, it goes last in its collection.
    func shortcut(for request: ShortcutEditorRequest) -> Shortcut? {
        guard canSave, let sequence else { return nil }
        let trimmedHint = hint.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = request.shortcut
        let sortIndex: Int
        if let existing, existing.collection == collection {
            sortIndex = existing.sortIndex
        } else {
            sortIndex = request.nextSortIndexByCollection[collection] ?? 0
        }
        return Shortcut(
            id: existing?.id ?? UUID(),
            starterID: existing?.starterID,
            collection: collection,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            hint: trimmedHint.isEmpty ? nil : trimmedHint,
            sequence: sequence,
            sortIndex: sortIndex,
            isHidden: existing?.isHidden ?? false
        )
    }

    func hasModifier(_ modifier: ShortcutModifiers) -> Bool {
        keyModifiers.contains(modifier)
    }

    mutating func setModifier(_ modifier: ShortcutModifiers, _ isOn: Bool) {
        if isOn {
            keyModifiers.insert(modifier)
        } else {
            keyModifiers.remove(modifier)
        }
    }
}

enum ShortcutEditorMode: String, CaseIterable, Identifiable {
    case text
    case control
    case key

    var id: String { rawValue }

    var title: String {
        switch self {
        case .text:
            "Text"
        case .control:
            "Ctrl"
        case .key:
            "Key"
        }
    }
}

/// What the collection editor holds: a name and an icon, a preset or an SF Symbol typed in, which wins when set.
struct ShortcutCollectionEditorDraft: Equatable {
    var title: String
    var selectedPreset: ShortcutCollectionIcon
    var symbolName: String

    init(request: ShortcutCollectionEditorRequest) {
        let icon = request.collection?.icon ?? .folder
        title = request.collection?.title ?? ""
        selectedPreset = icon
        symbolName = icon.editableSystemSymbolName ?? ""
    }

    var resolvedIcon: ShortcutCollectionIcon {
        let trimmedSymbol = symbolName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmedSymbol.isEmpty ? selectedPreset : .system(trimmedSymbol)
    }

    var isResolvedIconValid: Bool {
        switch resolvedIcon.rawValue {
        case ShortcutCollectionIcon.claude.rawValue, ShortcutCollectionIcon.codex.rawValue:
            return true
        default:
            #if canImport(UIKit)
            return UIImage(systemName: resolvedIcon.systemImageName) != nil
            #else
            return true
            #endif
        }
    }

    var iconDetailText: String {
        guard isResolvedIconValid else { return "Unknown SF Symbol" }
        if let symbolName = resolvedIcon.editableSystemSymbolName {
            return "SF Symbol: \(symbolName)"
        }
        return "Built-in icon"
    }

    var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && isResolvedIconValid
    }

    mutating func selectIcon(_ icon: ShortcutCollectionIcon) {
        selectedPreset = icon
        symbolName = icon.editableSystemSymbolName ?? ""
    }

    /// The collection to save: the edited one keeps its id, place and hidden state; a new one gets a custom id and
    /// goes last.
    func collection(for request: ShortcutCollectionEditorRequest) -> ShortcutCollection {
        let existing = request.collection
        return ShortcutCollection(
            id: existing?.id ?? ShortcutCollectionID(rawValue: "custom.\(UUID().uuidString.lowercased())"),
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            icon: resolvedIcon,
            sortIndex: existing?.sortIndex ?? request.nextSortIndex,
            isHidden: existing?.isHidden ?? false
        )
    }
}

struct ShortcutEditorRequest: Identifiable {
    let id = UUID()
    let shortcut: Shortcut?
    let defaultCollection: ShortcutCollectionID
    let collections: [ShortcutCollection]
    let favoriteOnSave: Bool
    let nextSortIndexByCollection: [ShortcutCollectionID: Int]

    static func new(
        defaultCollection: ShortcutCollectionID,
        favoriteOnSave: Bool = false,
        snapshot: ShortcutStoreSnapshot
    ) -> Self {
        ShortcutEditorRequest(
            shortcut: nil,
            defaultCollection: defaultCollection,
            collections: snapshot.collections,
            favoriteOnSave: favoriteOnSave,
            nextSortIndexByCollection: nextSortIndexes(in: snapshot)
        )
    }

    static func edit(
        _ shortcut: Shortcut,
        snapshot: ShortcutStoreSnapshot
    ) -> Self {
        ShortcutEditorRequest(
            shortcut: shortcut,
            defaultCollection: shortcut.collection,
            collections: snapshot.collections,
            favoriteOnSave: false,
            nextSortIndexByCollection: nextSortIndexes(in: snapshot)
        )
    }

    private static func nextSortIndexes(in snapshot: ShortcutStoreSnapshot) -> [ShortcutCollectionID: Int] {
        Dictionary(uniqueKeysWithValues: snapshot.collections.map { collection in
            let next = (snapshot.shortcuts(in: collection.id).map(\.sortIndex).max() ?? -1) + 1
            return (collection.id, next)
        })
    }
}

struct ShortcutCollectionEditorRequest: Identifiable {
    let id = UUID()
    let collection: ShortcutCollection?
    let nextSortIndex: Int

    static func new(snapshot: ShortcutStoreSnapshot) -> Self {
        ShortcutCollectionEditorRequest(
            collection: nil,
            nextSortIndex: (snapshot.collections.map(\.sortIndex).max() ?? -1) + 1
        )
    }

    static func edit(_ collection: ShortcutCollection) -> Self {
        ShortcutCollectionEditorRequest(
            collection: collection,
            nextSortIndex: collection.sortIndex
        )
    }
}
