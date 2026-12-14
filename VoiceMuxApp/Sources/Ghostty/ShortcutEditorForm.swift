import SwiftUI

/// The shortcut editor (the controls audit's D6): a Settings Form, its sections and fields as every other Settings
/// page draws them. What it edits is a `ShortcutEditorDraft`.
struct ShortcutEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let request: ShortcutEditorRequest
    let onSave: (Shortcut, Bool) -> Void

    @State private var draft: ShortcutEditorDraft
    @State private var isAskingToDiscard = false
    /// What the edit last kept: a draft that still makes it, as one opened and left untouched does, writes nothing.
    @State private var kept: Shortcut?
    @FocusState private var focusedField: Field?

    /// Editing a shortcut keeps each change as it is made; a new one is kept only by Save.
    private var isEditing: Bool { request.shortcut != nil }

    enum Field: String, CaseIterable, Hashable {
        case title, hint, text, control

        /// Words for people: the title and hint. The text and control key go to a shell as typed, so no
        /// capitals or corrections there.
        var isProse: Bool { self == .title || self == .hint }
    }

    init(
        request: ShortcutEditorRequest,
        onSave: @escaping (Shortcut, Bool) -> Void
    ) {
        self.request = request
        self.onSave = onSave
        _draft = State(initialValue: ShortcutEditorDraft(request: request))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(voiceMuxHeader: "Display") {
                    field("Title", placeholder: "Required", text: $draft.title, field: .title)
                    field("Hint", placeholder: "Optional", text: $draft.hint, field: .hint)
                    collectionPicker
                }
                .homeListRowSurface()

                Section(voiceMuxHeader: "Action") {
                    ShortcutEditorModePicker(selection: $draft.mode)
                    actionRows
                }
                .homeListRowSurface()

                if draft.sequence != nil {
                    Section(voiceMuxHeader: "Preview") {
                        ShortcutEditorPreviewRow(text: draft.previewText)
                    }
                    .homeListRowSurface()
                }
            }
            .libraryHomeGroupedScrollBackground()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(request.shortcut == nil ? "New Shortcut" : "Edit Shortcut")
            .navigationBarTitleDisplayMode(.inline)
            .shortcutEditorToolbar(
                isEditing: isEditing, canSave: draft.canSave, cancel: { dismiss() }, save: save, done: done
            )
            .onChange(of: draft) { _, draft in
                guard isEditing, let shortcut = draft.shortcut(for: request),
                      shortcut != (kept ?? request.shortcut) else { return }
                kept = shortcut
                onSave(shortcut, request.favoriteOnSave)
            }
            .askingBeforeDiscarding(
                isEditing && !draft.canSave,
                isAsking: $isAskingToDiscard,
                message: "The shortcut can't be kept as it is now. What you changed before that is kept.",
                identifier: "shortcut.editor",
                discard: { dismiss() }
            )
        }
    }

    private var collectionPicker: some View {
        VoiceMuxMenuPicker(
            title: "Collection",
            selection: $draft.collection,
            valueTitle: request.collections.first { $0.id == draft.collection }?.title ?? ""
        ) {
            ForEach(request.collections) { collection in
                Text(collection.title).tag(collection.id)
            }
        }
        .tint(.secondary)
    }

    @ViewBuilder
    private var actionRows: some View {
        switch draft.mode {
        case .text:
            field("Text", placeholder: "What to type", text: $draft.textValue, field: .text, axis: .vertical)
                .lineLimit(1 ... 4)
            Toggle("Auto-send Enter", isOn: $draft.submitText)
                .tint(VoiceMuxAccent.fill)

        case .control:
            field("Control key", placeholder: "c", text: $draft.controlValue, field: .control)

        case .key:
            VoiceMuxMenuPicker(title: "Key", selection: $draft.keyValue, valueTitle: draft.keyValue.displayTitle) {
                ForEach(ShortcutKey.allCases) { key in
                    Text(key.displayTitle).tag(key)
                }
            }
            .tint(.secondary)
            modifierToggle("Ctrl", .control)
            modifierToggle("Opt", .option)
            modifierToggle("Shift", .shift)
        }
    }

    private func field(
        _ title: String, placeholder: String, text: Binding<String>, field: Field, axis: Axis = .horizontal
    ) -> some View {
        ConnectionTextInputRow(
            title: title, placeholder: placeholder, text: text, focus: $focusedField, field: field,
            validationMessage: nil, textInputAutocapitalization: field.isProse ? .sentences : .never,
            autocorrectionDisabled: !field.isProse,
            // Return adds a line to a field that grows, so its key says so.
            submitLabel: axis == .vertical ? .return : .done, axis: axis,
            accessibilityIdentifier: "shortcut.editor.\(field.rawValue)",
            onSubmit: { focusedField = nil }
        )
    }

    private func modifierToggle(_ title: String, _ modifier: ShortcutModifiers) -> some View {
        Toggle(title, isOn: Binding(get: { draft.hasModifier(modifier) }, set: { draft.setModifier(modifier, $0) }))
            .tint(VoiceMuxAccent.fill)
    }

    /// Done: an edit is kept already, unless it can't be as it stands, when Done asks first.
    private func done() {
        if draft.canSave { dismiss() } else { isAskingToDiscard = true }
    }

    private func save() {
        guard let shortcut = draft.shortcut(for: request) else { return }
        onSave(shortcut, request.favoriteOnSave)
        dismiss()
    }
}

/// The collection editor: a name, and an icon picked from the suggestions or typed as an SF Symbol.
struct ShortcutCollectionEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let request: ShortcutCollectionEditorRequest
    let onSave: (ShortcutCollection) -> Void

    @State private var draft: ShortcutCollectionEditorDraft
    @State private var isAskingToDiscard = false
    /// What the edit last kept: a draft that still makes it, as one opened and left untouched does, writes nothing.
    @State private var kept: ShortcutCollection?
    @FocusState private var focusedField: Field?

    /// Editing a collection keeps each change as it is made; a new one is kept only by Save.
    private var isEditing: Bool { request.collection != nil }

    private enum Field: String, Hashable {
        case name, symbol
    }

    init(
        request: ShortcutCollectionEditorRequest,
        onSave: @escaping (ShortcutCollection) -> Void
    ) {
        self.request = request
        self.onSave = onSave
        _draft = State(initialValue: ShortcutCollectionEditorDraft(request: request))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(voiceMuxHeader: "Collection") {
                    field("Name", placeholder: "Required", text: $draft.title, field: .name)
                }
                .homeListRowSurface()

                Section(voiceMuxHeader: "Icon") {
                    ShortcutCollectionEditorIconSummaryRow(
                        icon: draft.resolvedIcon,
                        detailText: draft.iconDetailText,
                        isValid: draft.isResolvedIconValid
                    )
                    field("SF Symbol", placeholder: "folder", text: $draft.symbolName, field: .symbol)
                    iconSuggestions
                }
                .homeListRowSurface()
            }
            .libraryHomeGroupedScrollBackground()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(request.collection == nil ? "New Collection" : "Edit Collection")
            .navigationBarTitleDisplayMode(.inline)
            .shortcutEditorToolbar(
                isEditing: isEditing, canSave: draft.canSave, cancel: { dismiss() }, save: save, done: done
            )
            .onChange(of: draft) { _, draft in
                let collection = draft.collection(for: request)
                guard isEditing, draft.canSave, collection != (kept ?? request.collection) else { return }
                kept = collection
                onSave(collection)
            }
            .askingBeforeDiscarding(
                isEditing && !draft.canSave,
                isAsking: $isAskingToDiscard,
                message: "The collection can't be kept as it is now. What you changed before that is kept.",
                identifier: "shortcut.collection.editor",
                discard: { dismiss() }
            )
        }
    }

    private func field(_ title: String, placeholder: String, text: Binding<String>, field: Field) -> some View {
        ConnectionTextInputRow(
            title: title, placeholder: placeholder, text: text, focus: $focusedField, field: field,
            validationMessage: nil, textInputAutocapitalization: field == .name ? .sentences : .never,
            autocorrectionDisabled: field == .symbol, submitLabel: .done,
            accessibilityIdentifier: "shortcut.collection.editor.\(field.rawValue)",
            onSubmit: { focusedField = nil }
        )
    }

    private var iconSuggestions: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ShortcutCollectionIcon.suggestedIcons) { icon in
                    ShortcutCollectionIconSuggestionButton(
                        icon: icon,
                        isSelected: draft.resolvedIcon == icon,
                        action: { draft.selectIcon(icon) }
                    )
                }
            }
            .padding(.vertical, 6)
        }
    }

    /// Done: an edit is kept already, unless it can't be as it stands, when Done asks first.
    private func done() {
        if draft.canSave { dismiss() } else { isAskingToDiscard = true }
    }

    private func save() {
        onSave(draft.collection(for: request))
        dismiss()
    }
}

private extension View {
    /// A new shortcut or collection: Cancel and Save, as every Settings form's bar has them (P14). An edit keeps each
    /// change as it is made, so its bar has Done alone (the user's call of 2026-12-14).
    func shortcutEditorToolbar(
        isEditing: Bool,
        canSave: Bool,
        cancel: @escaping () -> Void,
        save: @escaping () -> Void,
        done: @escaping () -> Void
    ) -> some View {
        toolbar {
            if isEditing {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: done)
                        .formConfirmationStyle()
                        .accessibilityIdentifier("shortcut.editor.done") // the keyboard's return key is Done too
                }
            } else {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .formConfirmationStyle()
                        .disabled(!canSave)
                }
            }
        }
    }

    /// An edit that can't be kept as it stands asks before it closes, by Done or a pull: Keep Editing stays, Discard
    /// closes with the changes kept before it.
    func askingBeforeDiscarding(
        _ asks: Bool,
        isAsking: Binding<Bool>,
        message: String,
        identifier: String,
        discard: @escaping () -> Void
    ) -> some View {
        interactiveDismissDisabled(asks)
            .onSheetDismissAttempt {
                if asks { isAsking.wrappedValue = true }
            }
            .alert("Discard Changes?", isPresented: isAsking) {
                Button("Discard", role: .destructive, action: discard)
                    .accessibilityIdentifier("\(identifier).discard")
                Button("Keep Editing", role: .cancel) {}
                    .accessibilityIdentifier("\(identifier).keep-editing")
            } message: {
                Text(message)
            }
    }
}

/// Text, Ctrl or Key: segmented, as Settings' Theme is, or a menu where the segments don't fit.
private struct ShortcutEditorModePicker: View {
    @Binding var selection: ShortcutEditorMode

    var body: some View {
        VoiceMuxSegmentedPicker(title: "Action", selection: $selection, valueTitle: selection.title) {
            ForEach(ShortcutEditorMode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        }
    }
}

private struct ShortcutEditorPreviewRow: View {
    let text: String

    var body: some View {
        Text(text)
            .font(GhosttyShortcutTypography.shortcutCommandFull)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }
}

private struct ShortcutCollectionEditorIconSummaryRow: View {
    let icon: ShortcutCollectionIcon
    let detailText: String
    let isValid: Bool

    var body: some View {
        HStack(spacing: 14) {
            ShortcutCollectionIconView(icon: icon)
                .frame(width: 44, height: 44)
                .background(
                    VoiceMuxAppPalette.rowIconSurface,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 3) {
                Text(icon.displayTitle)
                    .font(VoiceMuxFont.headline)
                    .lineLimit(1)

                Text(detailText)
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(VoiceMuxAppPalette.secondary(when: isValid, else: ErrorSeverity.error.text))
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
            }

            Spacer(minLength: 0)
        }
        .frame(minHeight: 62, alignment: .center)
    }
}

private struct ShortcutCollectionIconSuggestionButton: View {
    let icon: ShortcutCollectionIcon
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button {
            Haptic.selection()
            action()
        } label: {
            ShortcutCollectionIconView(icon: icon)
                .foregroundStyle(VoiceMuxAppPalette.secondary(when: !isSelected, else: VoiceMuxAccent.fill))
                .frame(width: 32, height: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(ShortcutCollectionIconSuggestionButtonStyle())
        .accessibilityLabel(icon.displayTitle)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct ShortcutCollectionIconSuggestionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
