import SwiftUI

/// Which parts a live preview shows.
struct SetupPreviewParts: OptionSet, Hashable {
    let rawValue: Int

    static let terminal = SetupPreviewParts(rawValue: 1 << 0)
    static let composer = SetupPreviewParts(rawValue: 1 << 1)
    static let toolbar = SetupPreviewParts(rawValue: 1 << 2)
    static let menu = SetupPreviewParts(rawValue: 1 << 3)

    static let all: SetupPreviewParts = [.terminal, .composer, .toolbar, .menu]
    /// The order they stack in.
    static let allInOrder: [SetupPreviewParts] = [.terminal, .composer, .toolbar, .menu]
}

/// How the terminal, the composer, the toolbar and a toolbar menu will look with `settings`, redrawn as it changes.
/// The composer, toolbar and menu are look-alikes drawn from the same settings, not the live views, which need a
/// keyboard and a session (Setup/SetupPreviewParts.swift).
struct SetupLivePreview: View {
    let settings: TerminalSettings
    let parts: SetupPreviewParts
    let menu: SetupPreviewMenu

    init(settings: TerminalSettings, parts: SetupPreviewParts = [.terminal], menu: SetupPreviewMenu = .sample) {
        self.settings = settings
        self.parts = parts
        self.menu = menu
    }

    /// `parts`, in the order they stack. The menu draws its own toolbar under it, so with the menu the toolbar part
    /// goes.
    var shownParts: [SetupPreviewParts] {
        SetupPreviewParts.allInOrder.filter { part in
            parts.contains(part) && !(part == .toolbar && parts.contains(.menu))
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            ForEach(shownParts, id: \.rawValue) { part in
                switch part {
                case .terminal:
                    TerminalMiniPreview(settings: settings, showsCaption: false)
                        .accessibilityIdentifier("setup.preview.terminal")
                case .composer:
                    SetupComposerPreview(settings: settings)
                case .toolbar:
                    SetupToolbarPreview(settings: settings)
                default:
                    SetupMenuPreview(settings: settings, menu: menu)
                }
            }
        }
    }
}

extension View {
    /// A preview's row of keys as one element that names them all ("ctrl, esc, alt"), not a tiny element per key:
    /// the keys are a picture of the toolbar, with nothing to press.
    func setupPreviewKeys(_ items: [InputSurfaceItem], identifier: String) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel("Keys")
            .accessibilityValue(items.map(\.label).joined(separator: ", "))
            .accessibilityIdentifier(identifier)
    }
}
