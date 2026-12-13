import SwiftUI
import UIKit

/// Colours for the app's native chrome (Home, settings, sheets). Each resolves against the terminal theme in
/// the environment, so the native UI wears the same Ghostty theme as the terminal. Without a theme in the
/// environment it falls back to the system light/dark palette.
enum VoiceMuxAppPalette {
    static let background = VoiceMuxAppPaletteStyle(.background)
    static let rowSurface = VoiceMuxAppPaletteStyle(.rowSurface)
    /// Home's sections: the terminal background a shade darker (`ThemeShade`).
    static let homeRowSurface = VoiceMuxAppPaletteStyle(.homeRowSurface)
    static let separator = VoiceMuxAppPaletteStyle(.separator)
    static let sectionHeader = VoiceMuxAppPaletteStyle(.sectionHeader)
    static let rowIconForeground = VoiceMuxAppPaletteStyle(.rowIconForeground)
    static let rowIconSurface = VoiceMuxAppPaletteStyle(.rowIconSurface)
    /// A field's placeholder: the theme's text, faded, where the system's placeholder grey all but vanished on a
    /// light theme's fields (1.4 to 1.7:1 in Latte).
    static let placeholder = VoiceMuxAppPaletteStyle(.placeholder)

    /// `text` as a field's placeholder, in the theme's placeholder ink.
    static func placeholderText(_ text: String) -> Text {
        Text(text).foregroundStyle(placeholder)
    }
}

struct VoiceMuxAppPaletteStyle: ShapeStyle {
    enum Role: Sendable {
        case background
        case rowSurface
        case homeRowSurface
        case separator
        case sectionHeader
        case rowIconForeground
        case rowIconSurface
        case placeholder
    }

    let role: Role

    init(_ role: Role) {
        self.role = role
    }

    func resolve(in environment: EnvironmentValues) -> Color {
        color(for: environment.voicemuxAppTheme)
    }

    func color(for theme: TerminalTheme?) -> Color {
        Color(uiColor: uiColor(for: theme))
    }

    func uiColor(for theme: TerminalTheme?) -> UIColor {
        guard let theme else { return systemColor }
        let background = theme.terminalBackgroundUIColor
        let foreground = UIColor(voicemuxHex: theme.terminalForegroundHex)
        switch role {
        case .background:
            return background
        case .rowSurface:
            return theme.isLight
                ? background.voicemuxBlended(with: .white, fraction: 0.7)
                : background.voicemuxBlended(with: foreground, fraction: 0.07)
        case .homeRowSurface:
            return UIColor(voicemuxHex: ThemeShade.darker(theme.terminalBackgroundHex))
        case .separator:
            return foreground.withAlphaComponent(0.1)
        case .sectionHeader:
            // 65% of a light theme's dark text is too faint on its pale page (3.1:1 in Latte); 90% reads at 4.5:1
            // on the page and on Home's darker row shade too (5.5 and 5.0:1 in Latte).
            return foreground.withAlphaComponent(theme.isLight ? 0.9 : 0.65)
        case .rowIconForeground:
            return foreground.withAlphaComponent(0.85)
        case .rowIconSurface:
            return foreground.withAlphaComponent(0.08)
        case .placeholder:
            // About 3.4:1 on a field in Latte and in Mocha: plainly there, and still unlike typed text.
            return foreground.withAlphaComponent(theme.isLight ? 0.7 : 0.5)
        }
    }

    private var systemColor: UIColor {
        switch role {
        case .background: .voicemuxAppBackground
        case .rowSurface, .homeRowSurface: .voicemuxAppRowSurface
        case .separator: .voicemuxAppSeparator
        case .sectionHeader: .voicemuxAppSectionHeader
        case .rowIconForeground: .voicemuxAppRowIconForeground
        case .rowIconSurface: .voicemuxAppRowIconSurface
        case .placeholder: .placeholderText
        }
    }
}

private struct VoiceMuxAppThemeKey: EnvironmentKey {
    static let defaultValue: TerminalTheme? = nil
}

extension EnvironmentValues {
    /// The terminal theme the app's native chrome follows.
    var voicemuxAppTheme: TerminalTheme? {
        get { self[VoiceMuxAppThemeKey.self] }
        set { self[VoiceMuxAppThemeKey.self] = newValue }
    }
}

extension View {
    /// Dresses native chrome in `theme`: its colours, its light or dark appearance, and its accent as a field's caret,
    /// not the system's blue. The caret is set on UIKit's fields rather than as a SwiftUI tint, which iOS 26 also lays
    /// on every glass bar button (Home's Settings and Add, a server's Edit) that it draws in the bar's own ink. Before
    /// iOS 26 the accent is the tint as well (`VoiceMuxLegacyBarTint`).
    func voicemuxAppTheme(_ theme: TerminalTheme) -> some View {
        VoiceMuxAccent.theme = theme
        let caret = VoiceMuxAccent.uiColor(for: theme)
        UITextField.appearance().tintColor = caret
        UITextView.appearance().tintColor = caret
        return modifier(VoiceMuxLegacyBarTint()).toggleStyle(VoiceMuxSwitchStyle())
            .environment(\.voicemuxAppTheme, theme)
            .preferredColorScheme(theme.isLight ? .light : .dark)
    }
}

private struct VoiceMuxAppListRowSurface: ViewModifier {
    @Environment(\.voicemuxAppTheme) private var theme

    func body(content: Content) -> some View {
        content
            .listRowBackground(VoiceMuxAppPalette.rowSurface.color(for: theme))
            .listRowSeparatorTint(VoiceMuxAppPalette.separator.color(for: theme))
    }
}

typealias LibraryHomePalette = VoiceMuxAppPalette

/// Before iOS 26 a navigation bar's buttons (Home's Settings and Add Server, a pushed screen's back button) take the
/// stack's tint, which was the system's blue beside the theme's accent everywhere else. iOS 26 draws them on glass in
/// the bar's own colours, and keeps them.
struct VoiceMuxLegacyBarTint: ViewModifier {
    @Environment(\.voicemuxAppTheme) private var theme

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
        } else {
            content.tint(theme.map(VoiceMuxAccent.color(for:)) ?? VoiceMuxAccent.fill)
        }
    }
}

/// The accent circle buttons are one family, one size: the agent's orb wherever it's a button, a composer's send
/// button and the menu's swipe Edit button. Smaller on compact screens (`GhosttyPhoneChromeLayout.isCompact`:
/// landscape, or under 420 points wide), where the toolbar's groups go compact too.
enum AccentCircleMetrics {
    static let regularDiameter: CGFloat = 34
    static let compactDiameter: CGFloat = 30

    nonisolated static func diameter(isCompact: Bool) -> CGFloat {
        isCompact ? compactDiameter : regularDiameter
    }

    /// The glyph in a circle (the send button's arrow, the Edit button's pencil), in step with the circle.
    nonisolated static func glyphSize(isCompact: Bool) -> CGFloat {
        isCompact ? 14 : 16
    }
}

/// Whether the screen the app is on is compact, as `GhosttyPhoneChromeLayout.isCompact` says: for views that
/// aren't handed the terminal's chrome layout. The size class is read so a turn of the phone redraws the view.
@MainActor
@propertyWrapper
struct ScreenIsCompact: DynamicProperty {
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    init() {}

    var wrappedValue: Bool {
        _ = verticalSizeClass
        let screen = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.screen.bounds.size }
            .first ?? .zero
        return GhosttyPhoneChromeLayout(screenSize: screen).isCompact
    }
}

/// The app's accent, which follows the terminal theme on show: `voicemuxAppTheme` sets the theme it reads.
@MainActor
enum VoiceMuxAccent {
    /// The theme whose accent the app shows, set as the root view applies its theme.
    static var theme: TerminalTheme = TerminalSettings.default.theme

    static var fill: Color { Color(uiColor: uiFill) }
    /// Text and glyphs drawn on `fill`: white where it reads at 4.5:1, else dark ink (`TerminalTheme.accentInk`).
    static var onFill: Color { Color(uiColor: uiOnFill) }

    static var selectedFill: Color { fill.opacity(0.18) }

    static var uiFill: UIColor { uiColor(for: theme) }
    static var uiOnFill: UIColor { theme.accentInkUIColor }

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
    func voicemuxAppListRowSurface() -> some View {
        modifier(VoiceMuxAppListRowSurface())
    }

    func voicemuxAppGroupedScrollBackground() -> some View {
        scrollContentBackground(.hidden)
            .background(VoiceMuxAppPalette.background, ignoresSafeAreaEdges: .all)
    }

    @ViewBuilder
    func voicemuxSheetPresentationBackground() -> some View {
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


    /// A Home row on its section's surface, a shade darker than the terminal background.
    func homeListRowSurface() -> some View {
        modifier(HomeRowSurface(serverID: nil, session: nil))
    }

    /// Home's row surface, outlined in the agent's accent while the agent opens `session` on `serverID`.
    func homeListRowSurface(opening serverID: SavedServer.ID, session: String) -> some View {
        modifier(HomeRowSurface(serverID: serverID, session: session))
    }

    func libraryHomeGroupedScrollBackground() -> some View {
        voicemuxAppGroupedScrollBackground()
    }
}

extension UIColor {
    /// A color from `0xRRGGBB`, fully opaque.
    convenience init(voicemuxHex hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

extension UIColor {
    func voicemuxBlended(with other: UIColor, fraction: CGFloat) -> UIColor {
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

    static let voicemuxAppBackground = UIColor { traits in
        switch traits.userInterfaceStyle {
        case .dark:
            UIColor(red: 0.15, green: 0.17, blue: 0.21, alpha: 1.0)
        default:
            .systemGroupedBackground
        }
    }

    static let voicemuxAppRowSurface = UIColor { traits in
        switch traits.userInterfaceStyle {
        case .dark:
            UIColor(red: 0.21, green: 0.23, blue: 0.28, alpha: 1.0)
        default:
            .secondarySystemGroupedBackground
        }
    }

    static let voicemuxAppSeparator = UIColor { traits in
        switch traits.userInterfaceStyle {
        case .dark:
            UIColor.white.withAlphaComponent(0.08)
        default:
            .separator
        }
    }

    static let voicemuxAppSectionHeader = UIColor { traits in
        switch traits.userInterfaceStyle {
        case .dark:
            UIColor(red: 0.72, green: 0.74, blue: 0.80, alpha: 1.0)
        default:
            .secondaryLabel
        }
    }

    static let voicemuxAppRowIconForeground = UIColor { traits in
        switch traits.userInterfaceStyle {
        case .dark:
            UIColor(red: 0.79, green: 0.83, blue: 0.91, alpha: 1.0)
        default:
            .secondaryLabel
        }
    }

    static let voicemuxAppRowIconSurface = UIColor { traits in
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
    func voicemuxAppFont() -> some View {
        font(VoiceMuxFont.body)
    }
}

/// Dresses the UIKit-drawn parts of native chrome (navigation titles, bar buttons,
/// segmented controls) in the app font.
enum VoiceMuxFontAppearance {
    @MainActor
    static func apply() {
        let title: [NSAttributedString.Key: Any] = [.font: barFont(.headline, weight: .semibold)]
        let largeTitle: [NSAttributedString.Key: Any] = [.font: VoiceMuxFont.uiFont(.largeTitle, weight: .bold)]
        // The subtitle under a title (a server's user and host); without a color it would draw as primary text.
        let subtitle: [NSAttributedString.Key: Any] = [
            .font: barFont(.footnote),
            .foregroundColor: UIColor.secondaryLabel,
        ]

        let doneButton: [NSAttributedString.Key: Any] = [.font: barFont(.body, weight: .semibold)]

        func style(_ appearance: UINavigationBarAppearance) {
            appearance.titleTextAttributes = title
            appearance.largeTitleTextAttributes = largeTitle
            if #available(iOS 26.0, *) {
                appearance.subtitleTextAttributes = subtitle
                appearance.largeSubtitleTextAttributes = subtitle
            }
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

        let buttonFont: [NSAttributedString.Key: Any] = [.font: barFont(.body)]
        for state in [UIControl.State.normal, .highlighted, .disabled, .focused] {
            UIBarButtonItem.appearance().setTitleTextAttributes(buttonFont, for: state)
        }

        let segmentFont: [NSAttributedString.Key: Any] = [.font: VoiceMuxFont.uiFont(.footnote, weight: .medium)]
        UISegmentedControl.appearance().setTitleTextAttributes(segmentFont, for: .normal)
        UISegmentedControl.appearance().setTitleTextAttributes(segmentFont, for: .selected)
    }

    /// A navigation bar's inline title, subtitle and buttons stop growing at the system's extra large size, as
    /// UIKit's own do: past it, "New Server" and a server's name truncated between the bar's buttons. The large
    /// content viewer shows them bigger on a long press. Deliberate (user decision, 2026-12-07), not a missed
    /// Dynamic Type case: pinned by VoiceMuxFontTests.testNavTitlesStopGrowingAtExtraLarge.
    static func barFont(
        _ style: UIFont.TextStyle,
        weight: UIFont.Weight = .regular,
        compatibleWith traits: UITraitCollection? = nil
    ) -> UIFont {
        let font = VoiceMuxFont.uiFont(style, weight: weight, compatibleWith: traits)
        let largest = UIFont.preferredFont(
            forTextStyle: style,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .extraLarge)
        ).pointSize
        return font.pointSize > largest ? font.withSize(largest) : font
    }
}

private struct VoiceMuxRowLineLimit: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        content.lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
    }
}

extension View {
    /// One line at regular sizes; wraps at accessibility sizes so nothing is clipped.
    func voicemuxRowLineLimit() -> some View {
        modifier(VoiceMuxRowLineLimit())
    }
}

private struct LibraryHomeRowSurface: ViewModifier {
    @Environment(\.voicemuxAppTheme) private var theme

    func body(content: Content) -> some View {
        content
            .listRowBackground(Color.clear)
            .listRowSeparatorTint(VoiceMuxAppPalette.separator.color(for: theme))
    }
}

private struct HomeRowSurface: ViewModifier {
    let serverID: SavedServer.ID?
    let session: String?
    @Environment(\.voicemuxAppTheme) private var theme
    @Environment(\.agentHomeHighlight) private var highlight

    func body(content: Content) -> some View {
        let isOpening = serverID.flatMap { id in session.map { highlight?.matches(serverID: id, session: $0) ?? false } }
            ?? false
        content
            .listRowBackground(
                VoiceMuxAppPalette.homeRowSurface.color(for: theme)
                    .overlay {
                        if isOpening {
                            Rectangle().strokeBorder(AgentAccent.fill, lineWidth: 1.5)
                        }
                    }
            )
            .listRowSeparatorTint(VoiceMuxAppPalette.separator.color(for: theme))
    }
}

/// `ContentUnavailableView` with its title and description in VoiceMux's face; the stock view
/// draws both in the system font.
struct VoiceMuxUnavailableView<Actions: View>: View {
    let title: String
    let systemImage: String
    var description: String?
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        ContentUnavailableView {
            Label {
                Text(title)
                    .font(VoiceMuxFont.font(.title2, weight: .bold))
            } icon: {
                Image(systemName: systemImage)
            }
        } description: {
            if let description {
                Text(description)
                    .font(VoiceMuxFont.callout)
            }
        } actions: {
            actions()
        }
    }
}

extension VoiceMuxUnavailableView where Actions == EmptyView {
    init(title: String, systemImage: String, description: String? = nil) {
        self.init(title: title, systemImage: systemImage, description: description) { EmptyView() }
    }

    /// The stock search empty state, in VoiceMux's face.
    static func search(text: String) -> Self {
        Self(
            title: "No Results for \u{201C}\(text)\u{201D}",
            systemImage: "magnifyingglass",
            description: "Check the spelling or try a new search."
        )
    }
}

extension View {
    /// A primary action: the accent capsule, as Home's Add Server and the setup wizard's buttons.
    func voicemuxPrimaryAction() -> some View {
        self
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            // The accent fill with its text color, as every other primary action; untinted it took the system blue.
            .tint(VoiceMuxAccent.fill)
            .foregroundStyle(VoiceMuxAccent.onFill)
    }
}

/// A dot per page in the proportions of iOS's page dots, the current one brighter, both quieter than labels: the key
/// toolbar's pages and the setup wizard's steps. Hidden from VoiceOver; the owner says where it is.
struct VoiceMuxPageDots: View {
    let count: Int
    let current: Int

    var body: some View {
        let size = GhosttyKeyboardChromeSizing.pageDotSize
        HStack(spacing: GhosttyKeyboardChromeSizing.pageDotSpacing) {
            ForEach(0..<count, id: \.self) { index in
                Circle()
                    .fill(GhosttyPhoneChromePalette.chromeForeground.opacity(index == current ? 0.75 : 0.75 * 0.45))
                    .frame(width: size, height: size)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
