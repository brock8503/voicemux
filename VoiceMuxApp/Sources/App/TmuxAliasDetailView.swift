import SwiftUI

extension TmuxAlias {
    /// The `send=` or `insert=` text exactly as the server's config writes it, key tokens such as `{Enter}` and all,
    /// with any character that wouldn't show (a control or format character, like an escape or a direction
    /// override) written as `<U+XXXX>`, so what the alias sends can always be read.
    var visibleSourceText: String {
        sourceText.unicodeScalars.map { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate:
                String(format: "<U+%04X>", scalar.value)
            default:
                String(scalar)
            }
        }
        .joined()
    }

    var sends: Bool {
        if case .send = action { true } else { false }
    }
}

/// One of the server's tmux aliases, read-only: its label, hint, whether it sends or inserts, and the exact text
/// (spec Security: an alias's label may misdescribe it, so what it sends is always shown).
struct TmuxAliasDetailView: View {
    let alias: TmuxAlias

    var body: some View {
        List {
            Section {
                LabeledContent("Label", value: alias.label)
                    .accessibilityIdentifier("tmuxAlias.label")
                if let hint = alias.hint, !hint.isEmpty {
                    LabeledContent("Hint", value: hint)
                        .accessibilityIdentifier("tmuxAlias.hint")
                }
                LabeledContent("Name", value: "@\(alias.name)")
                LabeledContent("Action", value: alias.sends ? "Sends keys" : "Inserts text")
                    .accessibilityIdentifier("tmuxAlias.action")
            } footer: {
                Text(
                    alias.sends
                        ? "Sent to the focused pane of this server when you tap it."
                        : "Put in the composer's draft when you tap it, to edit before sending."
                )
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()

            Section {
                Text(alias.visibleSourceText)
                    .font(VoiceMuxFont.body)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("tmuxAlias.text")
            } header: {
                Text(alias.sends ? "Sends" : "Inserts")
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            } footer: {
                Text(
                    alias.sends
                        ? "Exactly as this server's tmux config writes it. Key tokens such as {Enter} are keys."
                        : "Exactly as this server's tmux config writes it. {Enter} is a new line, {Space} a space, "
                            + "and other key tokens are left out."
                )
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()
        }
        .libraryHomeGroupedScrollBackground()
        .navigationTitle(alias.label)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("tmuxAlias.detail")
    }
}

/// Hiding a list's aliases from the shortcut palette: which are hidden, and how to hide or show one.
struct TmuxAliasHiding {
    let hiddenNames: Set<String>
    let toggle: (TmuxAlias) -> Void
}

/// A list of the server's aliases, a tmux collection's or menu's, each opening its detail. A collection's list
/// offers Hide / Show from the palette (`hiding`) and keeps hidden aliases, marked, to show again; a menu's has no
/// palette to hide from.
struct TmuxAliasListView: View {
    let title: String
    let aliases: [TmuxAlias]
    var hiding: TmuxAliasHiding? = nil

    var body: some View {
        List {
            Section {
                // A menu may name an alias twice, so rows are told apart by place.
                ForEach(Array(aliases.enumerated()), id: \.offset) { _, alias in
                    row(alias)
                }
            } footer: {
                Text(
                    hiding == nil
                        ? "Set in this server's tmux config. Open one to see exactly what it sends."
                        : "Set in this server's tmux config. Open one to see exactly what it sends; swipe to hide "
                            + "one from the palette."
                )
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()
        }
        .libraryHomeGroupedScrollBackground()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ alias: TmuxAlias) -> some View {
        let isHidden = hiding?.hiddenNames.contains(alias.name) == true
        return NavigationLink {
            TmuxAliasDetailView(alias: alias)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(alias.label)
                        .font(VoiceMuxFont.body)
                        .foregroundStyle(
                            isHidden ? AnyShapeStyle(VoiceMuxAppPalette.sectionHeader) : AnyShapeStyle(.foreground)
                        )
                    Text(alias.sends ? "Sends keys" : "Inserts text")
                        .font(VoiceMuxFont.footnote)
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                }
                Spacer(minLength: 12)
                if isHidden {
                    Image(systemName: "eye.slash")
                        .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                        .accessibilityLabel("Hidden")
                }
            }
        }
        .accessibilityIdentifier("tmuxAliases.alias.\(alias.name)")
        .swipeActions(edge: .trailing) {
            if let hiding {
                Button {
                    hiding.toggle(alias)
                } label: {
                    Label(isHidden ? "Show" : "Hide", systemImage: isHidden ? "eye" : "eye.slash")
                }
                .tint(Color(uiColor: .systemIndigo))
                .accessibilityIdentifier("tmuxAliases.alias.\(alias.name).hide")
            }
        }
    }
}

extension TmuxMenu {
    /// The menu's aliases, in order, without its dividers.
    var aliases: [TmuxAlias] {
        entries.compactMap { entry in
            if case .alias(let alias) = entry { alias } else { nil }
        }
    }
}

/// An alias whose detail a sheet shows.
struct TmuxAliasDetailRequest: Identifiable {
    let alias: TmuxAlias
    var id: String { alias.name }
}
