import SwiftUI

/// A problem that stays until it is fixed and belongs to a place: a server, a form, the agent's drawer. In the
/// page's flow: the item's glyph in its severity's colour, a title that says what happened, an optional line on
/// how to fix it, at most two actions with the fix first, and an optional dismiss. The card is tinted by severity.
struct VoiceMuxNotice: View {
    struct Action {
        let title: String
        /// Nil gives `<notice>.action.<index>`.
        let identifier: String?
        /// What the button reports beyond its title, such as a cue that something points at it.
        let value: String
        let run: @MainActor () -> Void

        init(
            title: String, identifier: String? = nil, value: String = "", run: @escaping @MainActor () -> Void
        ) {
            self.title = title
            self.identifier = identifier
            self.value = value
            self.run = run
        }
    }

    let severity: ErrorSeverity
    let systemImage: String
    let title: String
    let line: String?
    let actions: [Action]
    let onDismiss: (() -> Void)?
    let identifier: String

    @Environment(\.voicemuxAppTheme) private var theme

    static let edgeOpacity = 0.35

    /// Subtler on a light page, where the same tint reads stronger.
    static func tintOpacity(isLight: Bool) -> Double { isLight ? 0.08 : 0.12 }

    init(
        severity: ErrorSeverity,
        systemImage: String,
        title: String,
        line: String?,
        actions: [Action] = [],
        onDismiss: (() -> Void)? = nil,
        identifier: String
    ) {
        self.severity = severity
        self.systemImage = systemImage
        self.title = title
        self.line = line
        self.actions = Array(actions.prefix(2))
        self.onDismiss = onDismiss
        self.identifier = identifier
    }

    /// The failure's own words: its title, and its fix as the line.
    init(
        _ copy: ErrorCopy,
        severity: ErrorSeverity,
        systemImage: String,
        actions: [Action] = [],
        onDismiss: (() -> Void)? = nil,
        identifier: String
    ) {
        self.init(
            severity: severity, systemImage: systemImage, title: copy.title, line: copy.fix, actions: actions,
            onDismiss: onDismiss, identifier: identifier
        )
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: systemImage)
                .font(VoiceMuxFont.font(.subheadline, weight: .semibold))
                .foregroundStyle(severity)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(VoiceMuxFont.font(.subheadline, weight: .semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("\(identifier).title")
                if let line {
                    Text(line)
                        .font(VoiceMuxFont.font(.caption))
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("\(identifier).line")
                }
                if !actions.isEmpty {
                    // Side by side where they fit; one under the other at large text sizes.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 16) { actionButtons }
                        VStack(alignment: .leading, spacing: 0) { actionButtons }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let onDismiss { dismissButton(onDismiss) }
        }
        .padding(12)
        .background(shape.fill(severity.opacity(Self.tintOpacity(isLight: theme?.isLight ?? false))))
        .overlay(shape.strokeBorder(severity.opacity(Self.edgeOpacity), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder private var actionButtons: some View {
        ForEach(Array(actions.enumerated()), id: \.offset) { index, action in
            // The 44-point height is the label's, so it is the button's to the touch and to VoiceOver too.
            Button { action.run() } label: { Text(action.title).frame(minHeight: 44).contentShape(Rectangle()) }
                .font(VoiceMuxFont.font(.subheadline, weight: index == 0 ? .semibold : .regular))
                .foregroundStyle(index == 0 ? AnyShapeStyle(VoiceMuxAccent.fill) : AnyShapeStyle(.primary))
                .buttonStyle(.borderless)
                .fixedSize()
                .accessibilityValue(action.value)
                .accessibilityIdentifier(action.identifier ?? "\(identifier).action.\(index)")
        }
    }

    private func dismissButton(_ dismiss: @escaping () -> Void) -> some View {
        Button(action: dismiss) {
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismiss")
        .accessibilityIdentifier("\(identifier).dismiss")
    }
}

extension View {
    /// A Notice as a list row: inset inside its section's card, or on its own, with no card, where it is the
    /// section's only row.
    @ViewBuilder
    func noticeListRow(standsAlone: Bool = false) -> some View {
        if standsAlone {
            listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
        } else {
            listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)).listRowSeparator(.hidden)
        }
    }
}
