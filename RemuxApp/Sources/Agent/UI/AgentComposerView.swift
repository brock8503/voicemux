import SwiftUI
import UIKit

/// The drawer's text box and send button. Only usable while the conversation is live; otherwise an empty box
/// says how to get going. A hardware keyboard's Return sends and Shift-Return starts a new line.
struct AgentComposerView: View {
    /// The draft, kept by the session so it outlasts the drawer's sheet.
    @Binding var text: String
    let isEnabled: Bool
    /// Set to have the text box take the keyboard once it is enabled; cleared once it has.
    var focusRequest: Binding<Bool> = .constant(false)
    let onSend: (String) -> Void

    @Environment(\.displayScale) private var displayScale
    /// The send button's glyph and circle, growing with the text.
    @ScaledMetric(relativeTo: .body) private var sendGlyphSize: CGFloat = 14
    @ScaledMetric(relativeTo: .body) private var sendDiameter: CGFloat = 34

    static let enabledPlaceholder = "Ask about this session…"
    static let disabledPlaceholder = "Start the conversation to type"

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSend: Bool { isEnabled && !trimmed.isEmpty }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        HStack(alignment: .bottom, spacing: 7) {
            AgentComposerTextField(text: $text, isEnabled: isEnabled, focusRequest: focusRequest, onReturn: send)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text(isEnabled ? Self.enabledPlaceholder : Self.disabledPlaceholder)
                            .font(RemuxFont.body)
                            .foregroundStyle(RemuxAppPalette.sectionHeader)
                            .lineLimit(1)
                            .padding(.horizontal, AgentComposerTextField.horizontalInset)
                            .padding(.vertical, AgentComposerTextField.verticalInset)
                            .allowsHitTesting(false)
                            .accessibilityHidden(isEnabled)
                    }
                }
                .background(shape.fill(RemuxAppPalette.rowSurface))
                .overlay(shape.strokeBorder(RemuxAppPalette.separator, lineWidth: 1 / max(displayScale, 1)))
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: sendGlyphSize, weight: .semibold))
                    .foregroundStyle(canSend ? AnyShapeStyle(AgentAccent.onFill) : AnyShapeStyle(RemuxAppPalette.rowIconForeground))
                    .frame(width: sendDiameter, height: sendDiameter)
                    .background(Circle().fill(canSend ? AnyShapeStyle(AgentAccent.fill) : AnyShapeStyle(RemuxAppPalette.rowIconSurface)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .accessibilityLabel("Send")
            .accessibilityIdentifier("agent.composer.send")
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private func send() {
        guard canSend else { return }
        let message = trimmed
        text = ""
        onSend(message)
    }
}

/// A growing multi-line `UITextView`, for the Return handling SwiftUI's text views don't offer.
struct AgentComposerTextField: UIViewRepresentable {
    @Binding var text: String
    let isEnabled: Bool
    var focusRequest: Binding<Bool> = .constant(false)
    let onReturn: () -> Void

    static let horizontalInset: CGFloat = 12
    static let verticalInset: CGFloat = 8
    static let maxLines: CGFloat = 5

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> AgentComposerUITextView {
        let view = AgentComposerUITextView()
        view.delegate = context.coordinator
        view.font = RemuxFont.uiFont(.body)
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear
        view.textColor = .label
        view.tintColor = AgentAccent.uiColor(.fill, theme: context.environment.remuxAppTheme)
        view.textContainerInset = UIEdgeInsets(
            top: Self.verticalInset, left: Self.horizontalInset - 5,
            bottom: Self.verticalInset, right: Self.horizontalInset - 5
        )
        view.isScrollEnabled = true
        view.returnKeyType = .default
        view.accessibilityIdentifier = "agent.composer.field"
        view.accessibilityLabel = "Message"
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: AgentComposerUITextView, context: Context) {
        context.coordinator.parent = self
        if view.text != text { view.text = text }
        // Read here so the text follows the terminal font size when it changes.
        let font = RemuxFont.uiFont(.body)
        if view.font != font { view.font = font }
        view.onReturn = { [weak coordinator = context.coordinator] in coordinator?.parent.onReturn() }
        view.isEditable = isEnabled
        // A draft left when the conversation stops stays, dimmed, until a new one starts.
        view.textColor = isEnabled ? .label : .secondaryLabel
        view.isComposerEnabled = isEnabled
        if !isEnabled, view.isFirstResponder { view.resignFirstResponder() }
        if isEnabled, focusRequest.wrappedValue {
            let request = focusRequest
            // Not during the update: taking the keyboard and clearing the request both change state.
            DispatchQueue.main.async {
                request.wrappedValue = false
                view.becomeFirstResponderWhenInWindow()
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: AgentComposerUITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 240
        let font = uiView.font ?? RemuxFont.uiFont(.body)
        let inset = uiView.textContainerInset.top + uiView.textContainerInset.bottom
        let minHeight = ceil(font.lineHeight + inset)
        let maxHeight = ceil(font.lineHeight * Self.maxLines + inset)
        let fitting = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: min(max(fitting, minHeight), maxHeight))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: AgentComposerTextField

        init(_ parent: AgentComposerTextField) {
            self.parent = parent
        }

        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text
        }
    }
}

/// Sends on a hardware keyboard's plain Return and starts a new line on Shift-Return; every other key goes to
/// the text view. The on-screen keyboard's Return still starts a new line.
final class AgentComposerUITextView: UITextView {
    var onReturn: (() -> Void)?
    /// Read by accessibility as `.notEnabled` when false.
    var isComposerEnabled = true

    /// Adds to UIKit's own traits rather than storing a value, which would freeze out the dynamic ones (while
    /// editing, the trait that gives the view keyboard focus).
    override var accessibilityTraits: UIAccessibilityTraits {
        get { isComposerEnabled ? super.accessibilityTraits : super.accessibilityTraits.union(.notEnabled) }
        set { super.accessibilityTraits = newValue }
    }

    /// Returns this view took, whose ends it also keeps from the text view.
    private var handledPresses: Set<UIPress> = []

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { RemuxExternalTextInput.shared.began(self) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { RemuxExternalTextInput.shared.ended(self) }
        return resigned
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { RemuxExternalTextInput.shared.ended(self) }
        if window != nil, becomesFirstResponderInWindow {
            becomesFirstResponderInWindow = false
            _ = becomeFirstResponder()
        }
    }

    /// Whether the view takes the keyboard once it is in a window, as asked before it was.
    private var becomesFirstResponderInWindow = false

    /// Takes the keyboard now when in a window, otherwise as soon as it is in one.
    func becomeFirstResponderWhenInWindow() {
        guard window != nil else {
            becomesFirstResponderInWindow = true
            return
        }
        _ = becomeFirstResponder()
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var rest = presses
        for press in presses {
            guard let key = press.key else { continue }
            switch AgentComposerKey.action(keyCode: key.keyCode, modifiers: key.modifierFlags, isComposing: markedTextRange != nil) {
            case .send:
                take(press, from: &rest)
                onReturn?()
            case .newline:
                take(press, from: &rest)
                insertText("\n")
            case .textView:
                break
            }
        }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    private func take(_ press: UIPress, from rest: inout Set<UIPress>) {
        handledPresses.insert(press)
        rest.remove(press)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = forget(presses)
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = forget(presses)
        if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
    }

    private func forget(_ presses: Set<UIPress>) -> Set<UIPress> {
        let handled = presses.intersection(handledPresses)
        handledPresses.subtract(handled)
        return presses.subtracting(handled)
    }
}

/// What a hardware key press does in the composer.
enum AgentComposerKey {
    enum Action: Equatable { case send, newline, textView }

    private static let modifiers: UIKeyModifierFlags = [.shift, .alternate, .command, .control]

    /// Return sends and Shift-Return starts a line. Any other key, Return with another modifier, and a Return
    /// that confirms marked text (an input method's composition) go to the text view.
    static func action(keyCode: UIKeyboardHIDUsage, modifiers flags: UIKeyModifierFlags, isComposing: Bool) -> Action {
        guard !isComposing, keyCode == .keyboardReturnOrEnter || keyCode == .keypadEnter else { return .textView }
        switch flags.intersection(modifiers) {
        case []: return .send
        case .shift: return .newline
        default: return .textView
        }
    }
}
