import SwiftUI
import UIKit

/// Colours for the app's native chrome (Home, settings, sheets). Each resolves against the terminal theme in
/// the environment, so the native UI wears the same Ghostty theme as the terminal. Without a theme in the
/// environment it falls back to the system light/dark palette.
enum RemuxAppPalette {
    static let background = RemuxAppPaletteStyle(.background)
    static let rowSurface = RemuxAppPaletteStyle(.rowSurface)
    static let separator = RemuxAppPaletteStyle(.separator)
    static let sectionHeader = RemuxAppPaletteStyle(.sectionHeader)
    static let rowIconForeground = RemuxAppPaletteStyle(.rowIconForeground)
    static let rowIconSurface = RemuxAppPaletteStyle(.rowIconSurface)
}

struct RemuxAppPaletteStyle: ShapeStyle {
    enum Role: Sendable {
        case background
        case rowSurface
        case separator
        case sectionHeader
        case rowIconForeground
        case rowIconSurface
    }

    let role: Role

    init(_ role: Role) {
        self.role = role
    }

    func resolve(in environment: EnvironmentValues) -> Color {
        color(for: environment.remuxAppTheme)
    }

    func color(for theme: TerminalTheme?) -> Color {
        Color(uiColor: uiColor(for: theme))
    }

    func uiColor(for theme: TerminalTheme?) -> UIColor {
        guard let theme else { return systemColor }
        let background = theme.terminalBackgroundUIColor
        let foreground = UIColor(remuxHex: theme.terminalForegroundHex)
        switch role {
        case .background:
            return background
        case .rowSurface:
            return theme.isLight
                ? background.remuxBlended(with: .white, fraction: 0.7)
                : background.remuxBlended(with: foreground, fraction: 0.07)
        case .separator:
            return foreground.withAlphaComponent(0.1)
        case .sectionHeader:
            return foreground.withAlphaComponent(0.65)
        case .rowIconForeground:
            return foreground.withAlphaComponent(0.85)
        case .rowIconSurface:
            return foreground.withAlphaComponent(0.08)
        }
    }

    private var systemColor: UIColor {
        switch role {
        case .background: .remuxAppBackground
        case .rowSurface: .remuxAppRowSurface
        case .separator: .remuxAppSeparator
        case .sectionHeader: .remuxAppSectionHeader
        case .rowIconForeground: .remuxAppRowIconForeground
        case .rowIconSurface: .remuxAppRowIconSurface
        }
    }
}

private struct RemuxAppThemeKey: EnvironmentKey {
    static let defaultValue: TerminalTheme? = nil
}

extension EnvironmentValues {
    /// The terminal theme the app's native chrome follows.
    var remuxAppTheme: TerminalTheme? {
        get { self[RemuxAppThemeKey.self] }
        set { self[RemuxAppThemeKey.self] = newValue }
    }
}

extension View {
    /// Dresses native chrome in `theme`: its colours and its light or dark appearance.
    func remuxAppTheme(_ theme: TerminalTheme) -> some View {
        RemuxAccent.theme = theme
        return environment(\.remuxAppTheme, theme)
            .preferredColorScheme(theme.isLight ? .light : .dark)
    }
}

private struct RemuxAppListRowSurface: ViewModifier {
    @Environment(\.remuxAppTheme) private var theme

    func body(content: Content) -> some View {
        content
            .listRowBackground(RemuxAppPalette.rowSurface.color(for: theme))
            .listRowSeparatorTint(RemuxAppPalette.separator.color(for: theme))
    }
}

typealias LibraryHomePalette = RemuxAppPalette

/// The app's accent, which follows the terminal theme on show: `remuxAppTheme` sets the theme it reads.
@MainActor
enum RemuxAccent {
    /// The theme whose accent the app shows, set as the root view applies its theme.
    static var theme: TerminalTheme = .ghosttyDefault

    static var fill: Color { Color(uiColor: uiFill) }
    /// Text and glyphs drawn on `fill`.
    static let onFill = Color.white

    static var selectedFill: Color { fill.opacity(0.18) }
    static var selectedStroke: Color { fill.opacity(0.76) }

    static var uiFill: UIColor { uiColor(for: theme) }
    static let uiOnFill = UIColor.white

    nonisolated static func uiColor(for theme: TerminalTheme) -> UIColor {
        let hex = theme.accentHex
        return UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }

    nonisolated static func color(for theme: TerminalTheme) -> Color { Color(uiColor: uiColor(for: theme)) }
}

extension View {
    func remuxAppListRowSurface() -> some View {
        modifier(RemuxAppListRowSurface())
    }

    func remuxAppGroupedScrollBackground() -> some View {
        scrollContentBackground(.hidden)
            .background(RemuxAppPalette.background, ignoresSafeAreaEdges: .all)
    }

    @ViewBuilder
    func remuxSheetPresentationBackground() -> some View {
        if #available(iOS 26.0, *) {
            self
        } else {
            presentationBackground(.regularMaterial)
        }
    }

    /// Home's rows have no surface of their own: they sit on the screen, split by inset hairlines.
    func libraryHomeListRowSurface() -> some View {
        modifier(LibraryHomeRowSurface())
    }

    /// The row surface, outlined in the agent's accent along the cell's own edge while the agent opens
    /// `session` on `serverID` (`agentHomeHighlight`).
    func libraryHomeListRowSurface(opening serverID: SavedServer.ID, session: String) -> some View {
        modifier(LibraryHomeOpeningRowSurface(serverID: serverID, session: session))
    }

    func libraryHomeGroupedScrollBackground() -> some View {
        remuxAppGroupedScrollBackground()
    }
}

extension UIColor {
    /// A color from `0xRRGGBB`, fully opaque.
    convenience init(remuxHex hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

extension UIColor {
    func remuxBlended(with other: UIColor, fraction: CGFloat) -> UIColor {
        var (r1, g1, b1, a1): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        var (r2, g2, b2, a2): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return UIColor(
            red: r1 + (r2 - r1) * fraction,
            green: g1 + (g2 - g1) * fraction,
            blue: b1 + (b2 - b1) * fraction,
            alpha: a1 + (a2 - a1) * fraction
        )
    }

    static let remuxAppBackground = UIColor { traits in
        switch traits.userInterfaceStyle {
        case .dark:
            UIColor(red: 0.15, green: 0.17, blue: 0.21, alpha: 1.0)
        default:
            .systemGroupedBackground
        }
    }

    static let remuxAppRowSurface = UIColor { traits in
        switch traits.userInterfaceStyle {
        case .dark:
            UIColor(red: 0.21, green: 0.23, blue: 0.28, alpha: 1.0)
        default:
            .secondarySystemGroupedBackground
        }
    }

    static let remuxAppSeparator = UIColor { traits in
        switch traits.userInterfaceStyle {
        case .dark:
            UIColor.white.withAlphaComponent(0.08)
        default:
            .separator
        }
    }

    static let remuxAppSectionHeader = UIColor { traits in
        switch traits.userInterfaceStyle {
        case .dark:
            UIColor(red: 0.72, green: 0.74, blue: 0.80, alpha: 1.0)
        default:
            .secondaryLabel
        }
    }

    static let remuxAppRowIconForeground = UIColor { traits in
        switch traits.userInterfaceStyle {
        case .dark:
            UIColor(red: 0.79, green: 0.83, blue: 0.91, alpha: 1.0)
        default:
            .secondaryLabel
        }
    }

    static let remuxAppRowIconSurface = UIColor { traits in
        switch traits.userInterfaceStyle {
        case .dark:
            UIColor.white.withAlphaComponent(0.07)
        default:
            .tertiarySystemFill
        }
    }
}

extension View {
    /// Sets JetBrains Mono as the default font.
    func remuxAppFont() -> some View {
        font(RemuxFont.body)
    }
}

/// Dresses the UIKit-drawn parts of native chrome (navigation titles, bar buttons,
/// segmented controls) in the app font.
enum RemuxFontAppearance {
    @MainActor
    static func apply() {
        let title: [NSAttributedString.Key: Any] = [.font: RemuxFont.uiFont(.headline, weight: .semibold)]
        let largeTitle: [NSAttributedString.Key: Any] = [.font: RemuxFont.uiFont(.largeTitle, weight: .bold)]

        let doneButton: [NSAttributedString.Key: Any] = [.font: RemuxFont.uiFont(.body, weight: .semibold)]

        func style(_ appearance: UINavigationBarAppearance) {
            appearance.titleTextAttributes = title
            appearance.largeTitleTextAttributes = largeTitle
            appearance.doneButtonAppearance.normal.titleTextAttributes = doneButton
            appearance.doneButtonAppearance.highlighted.titleTextAttributes = doneButton
            appearance.doneButtonAppearance.disabled.titleTextAttributes = doneButton
            appearance.doneButtonAppearance.focused.titleTextAttributes = doneButton
        }
        let standard = UINavigationBarAppearance()
        style(standard)
        let compact = UINavigationBarAppearance()
        style(compact)
        let scrollEdge = UINavigationBarAppearance()
        scrollEdge.configureWithTransparentBackground()
        style(scrollEdge)

        let bar = UINavigationBar.appearance()
        bar.standardAppearance = standard
        bar.compactAppearance = compact
        bar.compactScrollEdgeAppearance = scrollEdge
        bar.scrollEdgeAppearance = scrollEdge

        let buttonFont: [NSAttributedString.Key: Any] = [.font: RemuxFont.uiFont(.body)]
        for state in [UIControl.State.normal, .highlighted, .disabled, .focused] {
            UIBarButtonItem.appearance().setTitleTextAttributes(buttonFont, for: state)
        }

        let segmentFont: [NSAttributedString.Key: Any] = [.font: RemuxFont.uiFont(.footnote, weight: .medium)]
        UISegmentedControl.appearance().setTitleTextAttributes(segmentFont, for: .normal)
        UISegmentedControl.appearance().setTitleTextAttributes(segmentFont, for: .selected)
    }
}

private struct RemuxRowLineLimit: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        content.lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
    }
}

extension View {
    /// One line at regular sizes; wraps at accessibility sizes so nothing is clipped.
    func remuxRowLineLimit() -> some View {
        modifier(RemuxRowLineLimit())
    }
}

private struct LibraryHomeRowSurface: ViewModifier {
    @Environment(\.remuxAppTheme) private var theme

    func body(content: Content) -> some View {
        content
            .listRowBackground(Color.clear)
            .listRowSeparatorTint(RemuxAppPalette.separator.color(for: theme))
    }
}

private struct LibraryHomeOpeningRowSurface: ViewModifier {
    let serverID: SavedServer.ID
    let session: String

    @Environment(\.remuxAppTheme) private var theme
    @Environment(\.agentHomeHighlight) private var highlight

    func body(content: Content) -> some View {
        let isOpening = highlight?.matches(serverID: serverID, session: session) ?? false
        content
            .listRowBackground(
                Color.clear
                    .overlay {
                        if isOpening {
                            // With no cell surface, the row being opened is outlined on its own.
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(AgentAccent.fill, lineWidth: 1.5)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                        }
                    }
            )
            .listRowSeparatorTint(RemuxAppPalette.separator.color(for: theme))
    }
}
