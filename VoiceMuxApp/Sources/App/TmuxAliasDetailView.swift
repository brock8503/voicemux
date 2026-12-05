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

/// A list of the server's aliases, a tmux collection's or menu's, each opening its detail.
struct TmuxAliasListView: View {
    let title: String
    let aliases: [TmuxAlias]

    var body: some View {
        List {
            Section {
                // A menu may name an alias twice, so rows are told apart by place.
                ForEach(Array(aliases.enumerated()), id: \.offset) { _, alias in
                    NavigationLink {
                        TmuxAliasDetailView(alias: alias)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(alias.label)
                                .font(VoiceMuxFont.body)
                            Text(alias.sends ? "Sends keys" : "Inserts text")
                                .font(VoiceMuxFont.footnote)
                                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                        }
                    }
                    .accessibilityIdentifier("tmuxAliases.alias.\(alias.name)")
                }
            } footer: {
                Text("Set in this server's tmux config. Open one to see exactly what it sends.")
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
            .homeListRowSurface()
        }
        .libraryHomeGroupedScrollBackground()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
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
