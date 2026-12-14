import UIKit

/// The edit menu a short tap shows in the terminal while its keyboard is up (`GhosttySurfaceTapGesture`): Paste,
/// with text on the clipboard, and Select, which selects the word under the tap as a long press does. A tap while it
/// shows only takes it away.
@MainActor
final class GhosttyTerminalTapMenu: NSObject, @preconcurrency UIEditMenuInteractionDelegate {
    enum Item: Equatable {
        case paste
        case select
    }

    /// How long after the menu went away a tap still counts as the one that took it away: the menu goes at the
    /// touch, the tap ends after it.
    static let dismissingTapWindow: Duration = .milliseconds(500)

    /// Paste only with text to paste, known from `hasStrings`, which asks no permission to read the clipboard.
    nonisolated static func items(hasStrings: Bool) -> [Item] {
        hasStrings ? [.paste, .select] : [.select]
    }

    private(set) lazy var interaction = UIEditMenuInteraction(delegate: self)
    /// Whether the clipboard holds text, read when the menu opens.
    var hasStrings: () -> Bool = { UIPasteboard.general.hasStrings }
    /// Pastes into the terminal, its keyboard up.
    var onPaste: (() -> Void)?
    /// Selects the word at the point the menu opened at, in the view the menu belongs to.
    var onSelect: ((CGPoint) -> Void)?

    private var isPresented = false
    private var dismissedAt: ContinuousClock.Instant?
    private var point: CGPoint = .zero

    override init() {
        super.init()
        #if DEBUG
        _ = Self.seedsTestClipboard
        #endif
    }

    #if DEBUG
    /// For UI tests: `VOICEMUX_UI_TEST_CLIPBOARD` is put on the clipboard once, before the first menu, and an empty
    /// one empties it. The test runner's own writes, made from the background, don't reach the app.
    private static let seedsTestClipboard: Void = {
        let environment = VoiceMuxProcessEnvironment.current
        guard environment["VOICEMUX_UI_TESTING"] == "1", let text = environment["VOICEMUX_UI_TEST_CLIPBOARD"] else {
            return
        }
        if text.isEmpty {
            UIPasteboard.general.items = []
        } else {
            UIPasteboard.general.string = text
        }
    }()
    #endif

    /// Shows the menu at `point`, in the view `interaction` is added to, when the tap asks for it (`shows`).
    func present(at point: CGPoint, if shows: Bool) {
        guard shows else { return }
        self.point = point
        interaction.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
    }

    /// Whether a tap ending `now` is the one that takes the menu away, and nothing else; takes the menu away.
    func consumesTap(at now: ContinuousClock.Instant = .now) -> Bool {
        if isPresented {
            interaction.dismissMenu()
            menuDidDismiss(at: now)
            return true
        }
        return dismissedAt.map { now - $0 <= Self.dismissingTapWindow } ?? false
    }

    func menuDidPresent() {
        isPresented = true
        dismissedAt = nil
    }

    func menuDidDismiss(at now: ContinuousClock.Instant = .now) {
        guard isPresented else { return }
        isPresented = false
        dismissedAt = now
    }

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction,
        menuFor configuration: UIEditMenuConfiguration,
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        let point = self.point
        // The system's own Paste, when the responder chain offers one, pastes without asking leave to read the
        // clipboard; ours reads it through the terminal's paste, which may ask.
        let systemPaste = Self.systemPaste(in: suggestedActions)
        let pasteImage = UIImage(systemName: "doc.on.clipboard")
        return UIMenu(children: Self.items(hasStrings: hasStrings()).map { item in
            switch item {
            case .paste:
                systemPaste ?? UIAction(title: "Paste", image: pasteImage) { [weak self] _ in
                    self?.onPaste?()
                }
            case .select:
                UIAction(title: "Select", image: UIImage(systemName: "selection.pin.in.out")) { [weak self] _ in
                    self?.onSelect?(point)
                }
            }
        })
    }

    /// The system's Paste among `elements`, the edit menu's suggested actions, however deep.
    private static func systemPaste(in elements: [UIMenuElement]) -> UIMenuElement? {
        for element in elements {
            let paste = #selector(UIResponderStandardEditActions.paste(_:))
            if let command = element as? UICommand, command.action == paste {
                return command
            }
            if let menu = element as? UIMenu, let found = systemPaste(in: menu.children) { return found }
        }
        return nil
    }

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction,
        willPresentMenuFor configuration: UIEditMenuConfiguration,
        animator: any UIEditMenuInteractionAnimating
    ) {
        menuDidPresent()
    }

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction,
        willDismissMenuFor configuration: UIEditMenuConfiguration,
        animator: any UIEditMenuInteractionAnimating
    ) {
        menuDidDismiss()
    }
}

extension GhosttyCompositeViewportContainerView {
    /// The terminal's tap menu, its Select to the word at the tap; its Paste is the screen's
    /// (`GhosttySingleViewportView.pasteIntoTerminal`).
    func makeTapMenu() -> GhosttyTerminalTapMenu {
        let menu = GhosttyTerminalTapMenu()
        menu.onSelect = { [weak self] point in self?.selectWord(at: point) }
        return menu
    }

    // The menu's interaction is on this view, and UIKit shows the system's Paste only when this view's responder
    // chain can paste; the terminal's input, the first responder, isn't in it. So this view pastes, into the
    // terminal.
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(UIResponderStandardEditActions.paste(_:)) {
            return tapMenu.onPaste != nil && tapMenu.hasStrings()
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        tapMenu.onPaste?()
    }

    /// Shows the tap menu at `point` when the tap asks for it (`GhosttySurfaceTapGesture.showsEditMenu`).
    func presentTapMenu(
        at point: CGPoint,
        mouseCaptured: Bool,
        showsKeyboard: Bool,
        _ image: GhosttyTerminalImage?,
        _ preview: TerminalPreviewCandidate?
    ) {
        tapMenu.present(at: point, if: GhosttySurfaceTapGesture.showsEditMenu(
            mouseCaptured: mouseCaptured, showsKeyboard: showsKeyboard, keyboardUp: isTerminalKeyboardUp?() == true,
            image: image, preview: preview
        ))
    }
}
