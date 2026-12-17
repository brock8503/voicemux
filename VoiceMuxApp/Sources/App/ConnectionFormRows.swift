import SwiftUI

/// A form's text field: its title over the field, a clear button while it is focused, then a problem in red or else
/// a note. `isSecure` hides what is typed, for a password or a key. Every text field of Settings and setup draws
/// with it (the controls audit's P12): Add Server, setup's Connect a server and Voice step, and the Agent's fields.
struct ConnectionTextInputRow<Field: Hashable>: View {
    struct Note {
        let text: String
        var detail: String?
    }

    let title: String
    let placeholder: String
    @Binding var text: String
    let focus: FocusState<Field?>.Binding
    let field: Field
    let validationMessage: String?
    var textInputAutocapitalization: TextInputAutocapitalization = .never
    var autocorrectionDisabled = true
    var keyboardType: UIKeyboardType = .default
    /// .oneTimeCode for a key: iOS offers to save any other secure field to Passwords once its row leaves the screen,
    /// and that prompt covers the form.
    var textContentType: UITextContentType?
    var submitLabel: SubmitLabel = .next
    /// `.vertical` grows the field to more lines as it fills, for text that runs long (a shortcut's text).
    var axis: Axis = .horizontal
    var isSecure = false
    var note: Note?
    let accessibilityIdentifier: String
    let onSubmit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(VoiceMuxFont.font(.footnote, weight: .semibold))
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
                .captionHiddenFromVoiceOver()

            HStack(spacing: 8) {
                inputField(placeholder: placeholder)
                    .textInputAutocapitalization(textInputAutocapitalization)
                    .autocorrectionDisabled(autocorrectionDisabled)
                    .keyboardType(keyboardType)
                    .textContentType(textContentType)
                    .font(VoiceMuxFont.body)
                    .multilineTextAlignment(.leading)
                    .focused(focus, equals: field)
                    .submitLabel(submitLabel)
                    .onSubmit(onSubmit)
                    .accessibilityLabel(title)
                    .accessibilityIdentifier(accessibilityIdentifier)

                // The system text field's clear button, which SwiftUI's TextField doesn't offer.
                if focus.wrappedValue == field && !text.isEmpty {
                    Button {
                        text = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                            // A target big enough to hit; the padding taken back below keeps the row's layout.
                            // It never grows left of the glyph, so a tap at the end of the text is the field's.
                            .padding(ClearTarget.outset)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(ClearTarget.taken)
                    .accessibilityLabel("Clear")
                    .accessibilityIdentifier("\(accessibilityIdentifier).clear")
                }
            }

            if let validationMessage {
                Text(validationMessage)
                    .font(VoiceMuxFont.footnote)
                    .foregroundStyle(ErrorSeverity.error.text)
                    .accessibilityIdentifier("\(accessibilityIdentifier).error")
            } else if let note {
                VStack(alignment: .leading, spacing: 2) {
                    Text(note.text)
                        .accessibilityIdentifier("\(accessibilityIdentifier).note")
                    if let detail = note.detail {
                        Text(detail)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("\(accessibilityIdentifier).note.detail")
                    }
                }
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(VoiceMuxAppPalette.sectionHeader)
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture {
            focus.wrappedValue = field
        }
    }

    @ViewBuilder
    private func inputField(placeholder: String) -> some View {
        let prompt = VoiceMuxAppPalette.placeholderText(placeholder)
        if isSecure {
            // Kept a line high with no placeholder, as when a form clears it while closing.
            SecureField(placeholder, text: $text, prompt: prompt)
                .frame(minHeight: 28)
        } else {
            TextField(placeholder, text: $text, prompt: prompt, axis: axis)
        }
    }
}

/// What a server form's action row did, in place of its icon and subtitle.
struct ConnectionActionOutcome {
    let message: String
    let systemImage: String
    let style: AnyShapeStyle
    let accessibilityIdentifier: String
}

/// An action row's label in a server form, such as Install on Server: an icon, the title, and a line under it. Once
/// the action has run, its outcome takes the place of the icon and the line.
struct ConnectionActionRowLabel: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let outcome: ConnectionActionOutcome?

    var body: some View {
        let style = outcome?.style ?? AnyShapeStyle(VoiceMuxAppPalette.sectionHeader)
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: outcome?.systemImage ?? systemImage)
                .font(VoiceMuxFont.font(.body, weight: .semibold))
                .foregroundStyle(style)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .foregroundStyle(.primary)

                Group {
                    if let outcome {
                        Text(outcome.message)
                            .accessibilityIdentifier(outcome.accessibilityIdentifier)
                    } else {
                        Text(subtitle)
                    }
                }
                .font(VoiceMuxFont.footnote)
                .foregroundStyle(style)
            }

            Spacer(minLength: 12)
        }
        .contentShape(Rectangle())
    }
}

private extension View {
    /// The field carries the caption's title as its label; read here too, VoiceOver would say it twice. Only from
    /// iOS 26: on iOS 18 any hiding of the caption (accessibilityHidden, or an empty representation) left the
    /// field's frame where the keyboard had pushed it, so once the keyboard had gone a tap or VoiceOver went to the
    /// row above. There the title is read twice instead.
    @ViewBuilder
    func captionHiddenFromVoiceOver() -> some View {
        if #available(iOS 26.0, *) {
            accessibilityHidden(true)
        } else {
            self
        }
    }
}

/// The field's Clear button: a target at least 44 pt each way, from its glyph's left edge rightwards. It never
/// reaches left of the glyph, so the 8 pt gap and a tap at the end of the text still place the cursor.
private enum ClearTarget {
    static let outset = EdgeInsets(top: 16, leading: 0, bottom: 16, trailing: 25)
    static let taken = EdgeInsets(top: -16, leading: 0, bottom: -16, trailing: -25)
}
