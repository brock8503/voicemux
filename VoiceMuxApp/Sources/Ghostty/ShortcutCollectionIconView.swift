import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct ShortcutPaletteTabIcon: View {
    let tab: ShortcutPaletteTabID
    let snapshot: ShortcutStoreSnapshot

    var body: some View {
        switch tab {
        case .favorites:
            Image(systemName: "star")
                .font(.system(size: 16, weight: .semibold))
                .symbolRenderingMode(.monochrome)
        case .collection(let collection):
            ShortcutCollectionIconView(
                icon: snapshot.collection(id: collection)?.icon ?? .folder,
                variant: .tab
            )
        case .appAction(let action):
            Image(systemName: action.systemImageName)
                .font(.system(size: 16, weight: .semibold))
                .symbolRenderingMode(.monochrome)
        }
    }
}

struct ShortcutCollectionIconView: View {
    enum Variant {
        case tab
        case settings
        /// A Settings list row's: grows with the text beside it, as Home's row glyphs do, in a 26-point frame at
        /// the usual size.
        case row
    }

    let icon: ShortcutCollectionIcon
    var variant: Variant = .settings
    @ScaledMetric(relativeTo: .body) private var rowScale: CGFloat = 1

    private var scale: CGFloat { variant == .row ? rowScale : 1 }

    var body: some View {
        if variant == .row {
            glyph.frame(width: 26 * scale, height: 26 * scale)
        } else {
            glyph
        }
    }

    @ViewBuilder
    private var glyph: some View {
        switch icon.rawValue {
        case ShortcutCollectionIcon.claude.rawValue:
            Image("ShortcutClaudeMark")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(
                    width: (variant == .tab ? 18.5 : 19.5) * scale,
                    height: (variant == .tab ? 18.5 : 19.5) * scale
                )
        case ShortcutCollectionIcon.codex.rawValue:
            Image("ShortcutOpenAIMark")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(
                    width: (variant == .tab ? 18.5 : 19.5) * scale,
                    height: (variant == .tab ? 18.5 : 19.5) * scale
                )
        default:
            Image(systemName: resolvedSystemImageName)
                .font(.system(size: (variant == .tab ? 16 : 15.5) * scale, weight: .semibold))
                .symbolRenderingMode(.monochrome)
        }
    }

    private var resolvedSystemImageName: String {
        #if canImport(UIKit)
        UIImage(systemName: icon.systemImageName) == nil ? "questionmark.circle" : icon.systemImageName
        #else
        icon.systemImageName
        #endif
    }
}
