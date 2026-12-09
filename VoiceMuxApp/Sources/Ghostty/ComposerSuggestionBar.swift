import UIKit

/// The spelling choices for a tapped word, in a capsule floating on top of the keyboard, as iOS 26's form
/// accessory bar does, in the keyboard's own background colour: the word as typed first, in quotes, then its
/// replacements, in slots a third of the capsule wide split by hairlines. Nothing is picked out until a finger is on
/// a slot, which then lights up in a key's colour, the hairlines beside it hiding; lifting on it picks it. More than
/// three scroll sideways under the finger, the next peeking in at the edge, so the capsule is never wider than the
/// screen.
final class ComposerSuggestionBar: UIInputView {
    /// The capsule's height, the gap above it, and the gap between it and the keyboard.
    struct Size: Equatable {
        let capsuleHeight: CGFloat
        let topMargin: CGFloat
        let keyboardGap: CGFloat
        /// The accessory's height.
        var height: CGFloat { capsuleHeight + topMargin + keyboardGap }
    }

    /// Standing tall: the capsule clear of the keys.
    static let regular = Size(capsuleHeight: 46, topMargin: 2, keyboardGap: 10)
    /// A phone on its side: the keyboard takes most of the screen, and the composer above it has no room left to
    /// rise, so the capsule stands slimmer and closer to the keys, under the composer's send row.
    static let compact = Size(capsuleHeight: 36, topMargin: 1, keyboardGap: 2)
    static var height: CGFloat { regular.height }

    static func size(for traits: UITraitCollection) -> Size {
        traits.verticalSizeClass == .compact ? compact : regular
    }
    /// The least the capsule stands in from the screen's sides, or more where the safe area asks for it.
    static let sideInset: CGFloat = 10
    /// Three slots fill the capsule. With more choices than that, slightly narrower ones let the fourth peek in at
    /// the edge, so it's plain the row scrolls.
    static let slotsAcross: CGFloat = 3
    static let slotsAcrossWithMore: CGFloat = 3.6

    private let capsule = ComposerSuggestionCapsule()
    private let scrollView = ComposerSuggestionScrollView()
    private var buttons: [UIButton] = []
    private var dividers: [UIView] = []
    private var onPick: ((String) -> Void)?
    private var heightConstraint: NSLayoutConstraint?
    /// The size the bar has now, for the screen's height.
    private(set) var size = ComposerSuggestionBar.regular

    init(identifier: String) {
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: Self.height), inputViewStyle: .default)
        allowsSelfSizing = true
        translatesAutoresizingMaskIntoConstraints = false
        let heightConstraint = heightAnchor.constraint(equalToConstant: size.height)
        heightConstraint.isActive = true
        self.heightConstraint = heightConstraint
        registerForTraitChanges([UITraitVerticalSizeClass.self]) { (bar: Self, _) in bar.fitToScreen() }
        // The keyboard moves the bar without laying it out again: where it rests is told once the keyboard has.
        for name in [UIResponder.keyboardDidShowNotification, UIResponder.keyboardDidChangeFrameNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(keyboardDidMove), name: name, object: nil)
        }
        backgroundColor = .clear
        addSubview(capsule)
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = false
        scrollView.decelerationRate = .normal
        // A slot lights up as soon as a finger is on it; a finger that moves on scrolls, taking the touch back.
        scrollView.delaysContentTouches = false
        capsule.contentView.addSubview(scrollView)
        accessibilityIdentifier = identifier
        accessibilityLabel = "Spelling suggestions"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Takes the size for the screen's height, as the phone turns: its own traits once on a screen, before that the
    /// traits of the view it is about to stand over. The frame goes with the constraint: iOS sizes the keyboard, and
    /// SwiftUI's inset, from the frame the row has as it becomes the accessory.
    func fitToScreen(_ traits: UITraitCollection? = nil) {
        let size = Self.size(for: traits ?? traitCollection)
        guard size != self.size else { return }
        self.size = size
        heightConstraint?.constant = size.height
        frame.size.height = size.height
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { fitToScreen() }
        reportPlacement()
    }

    @objc private func keyboardDidMove() { reportPlacement() }

    /// Tells `ComposerSuggestionBarPlacement` where the bar's top is on the screen, or that it's gone.
    private func reportPlacement() {
        guard let window, !isHidden else {
            ComposerSuggestionBarPlacement.shared.update(top: nil, height: 0)
            return
        }
        let frame = window.convert(convert(bounds, to: window), to: window.screen.coordinateSpace)
        ComposerSuggestionBarPlacement.shared.update(top: frame.minY, height: frame.height)
    }

    /// Shows `word` as typed, in quotes, then `guesses`, best first, and calls `onPick` with the one tapped: the
    /// word itself keeps it.
    func show(_ guesses: [String], for word: String, identifier: String, onPick: @escaping (String) -> Void) {
        self.onPick = onPick
        accessibilityLabel = "Spelling suggestions for \(word)"
        buttons.forEach { $0.removeFromSuperview() }
        dividers.forEach { $0.removeFromSuperview() }
        let keep = slotButton(
            title: "\u{201C}\(word)\u{201D}", choice: word, label: "Keep \(word)", identifier: "\(identifier).keep"
        )
        buttons = [keep] + guesses.enumerated().map { index, guess in
            slotButton(title: guess, choice: guess, label: "Replace with \(guess)", identifier: "\(identifier).guess.\(index)")
        }
        dividers = (0..<max(0, buttons.count - 1)).map { _ in
            let divider = UIView()
            divider.backgroundColor = Self.divider
            divider.isUserInteractionEnabled = false
            scrollView.addSubview(divider)
            return divider
        }
        scrollView.contentOffset = .zero
        setNeedsLayout()
    }

    private func slotButton(title: String, choice: String, label: String, identifier: String) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.title = title
        configuration.baseForegroundColor = Self.ink
        configuration.titleLineBreakMode = .byTruncatingMiddle
        configuration.cornerStyle = .capsule
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFont.systemFont(ofSize: 17)
            return attributes
        }
        // Picked as the finger lifts on it, as a key is.
        let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
            self?.onPick?(choice)
        })
        button.configurationUpdateHandler = { [weak self] button in
            var configuration = button.configuration
            configuration?.background.backgroundColor = button.isHighlighted ? Self.pressed : .clear
            button.configuration = configuration
            self?.showDividers()
        }
        button.accessibilityLabel = label
        button.accessibilityIdentifier = identifier
        scrollView.addSubview(button)
        return button
    }

    /// The hairlines, but for the two beside a slot under a finger.
    private func showDividers() {
        let pressed = buttons.firstIndex(where: \.isHighlighted)
        for (index, divider) in dividers.enumerated() {
            divider.isHidden = pressed.map { index == $0 || index == $0 - 1 } ?? false
        }
    }

    /// The words, as the keys write theirs.
    private static let ink = ComposerKeyboardColors.ink

    /// The hairlines between slots.
    private static let divider = ComposerKeyboardColors.hairline

    /// A slot under a finger: a key's colour, as if a key lit up.
    private static let pressed = ComposerKeyboardColors.key

    /// Draws in the keyboard's appearance: `.dark` or `.light`, or for `.default` the style of the text view it
    /// types into, `style`, which the keyboard follows then. The bar's own window needn't have that style.
    func matchKeyboard(_ appearance: UIKeyboardAppearance, style: UIUserInterfaceStyle) {
        overrideUserInterfaceStyle = switch appearance {
        case .dark: .dark
        case .light: .light
        default: style
        }
    }

    /// How far a pressed slot's key colour stands in from the capsule's edge.
    private static let pressInset: CGFloat = 4

    /// The capsule's frame in the accessory.
    var capsuleFrame: CGRect {
        let left = max(Self.sideInset, safeAreaInsets.left + 4)
        let right = max(Self.sideInset, safeAreaInsets.right + 4)
        return CGRect(
            x: left, y: size.topMargin,
            width: max(0, bounds.width - left - right), height: size.capsuleHeight
        )
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        reportPlacement()
        let frame = capsuleFrame
        capsule.frame = frame
        // In the capsule's own bounds: its content view takes its frame only in the capsule's layout, after this.
        scrollView.frame = CGRect(origin: .zero, size: frame.size)
        let width = scrollView.bounds.width
        let across = buttons.count > Int(Self.slotsAcross) ? Self.slotsAcrossWithMore : Self.slotsAcross
        let slot = (width / across).rounded(.down)
        let height = scrollView.bounds.height
        for (index, button) in buttons.enumerated() {
            button.frame = CGRect(x: CGFloat(index) * slot, y: 0, width: slot, height: height)
                .insetBy(dx: Self.pressInset, dy: Self.pressInset)
        }
        let dividerHeight: CGFloat = 22
        for (index, divider) in dividers.enumerated() {
            divider.frame = CGRect(
                x: CGFloat(index + 1) * slot - 0.5, y: ((height - dividerHeight) / 2).rounded(),
                width: 1, height: dividerHeight
            )
        }
        scrollView.contentSize = CGSize(width: slot * CGFloat(buttons.count), height: height)
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    /// Only the capsule takes touches: the gaps around it are the screen's.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        capsule.frame.contains(point)
    }

    /// Whether more choices lie past the right edge, for the tests.
    var scrollsSideways: Bool { scrollView.contentSize.width > scrollView.bounds.width + 1 }
}

/// Where the spelling row stands on the screen while it's up: the screen lifts its composer onto the row's top where
/// SwiftUI's keyboard inset leaves the row out and the row would cover the composer's send row.
@MainActor
final class ComposerSuggestionBarPlacement: ObservableObject {
    static let shared = ComposerSuggestionBarPlacement()

    /// The row's top edge in screen points, nil while there is no row on a screen.
    @Published private(set) var top: CGFloat?
    /// The row's height, the most the inset can leave out.
    private(set) var height: CGFloat = 0

    func update(top: CGFloat?, height: CGFloat) {
        let top = top.map { $0.rounded(.down) }
        self.height = height
        guard top != self.top else { return }
        self.top = top
    }

    /// How far the row reaches above the top of SwiftUI's keyboard inset, `insetTop` in screen points: what the
    /// composer standing on that inset must still rise to clear the row. Nothing without a row, and never more than
    /// the row is tall.
    static func shortfall(rowTop: CGFloat?, rowHeight: CGFloat, insetTop: CGFloat) -> CGFloat {
        guard let rowTop, rowTop.isFinite, insetTop.isFinite, rowHeight > 0 else { return 0 }
        let shortfall = insetTop - rowTop
        guard shortfall > 0.5 else { return 0 }
        return min(shortfall, rowHeight).rounded(.up)
    }
}

/// A scroll view a finger on a slot can still scroll: the slot gives the touch up once it moves.
private final class ComposerSuggestionScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool { true }
}

/// The system keyboard's colours, as its background and its keys draw them, dark and light.
enum ComposerKeyboardColors {
    /// Words and glyphs, as the keys write theirs.
    static let ink = UIColor { traits in
        traits.userInterfaceStyle == .dark ? .white : .black
    }

    /// A faint line or track on the keyboard's background, such as the hairlines between slots.
    static let hairline = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.16) : UIColor(white: 0, alpha: 0.14)
    }

    /// Behind the keys.
    static let background = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(voicemuxHex: 0x222327) : UIColor(voicemuxHex: 0xDDE0E5)
    }

    /// A letter key.
    static let key = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(voicemuxHex: 0x464549) : .white
    }

    /// The hairline round the capsule: the background is within a shade of most terminals' (#222327 on Dracula's
    /// #282A36), so without it the capsule's edge all but vanishes into the terminal above.
    static let rim = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.1) : UIColor(white: 0, alpha: 0.07)
    }
}

/// The capsule: the keyboard's background colour, solid, so it reads as part of the keyboard and the terminal
/// behind it doesn't tint it, with a faint hairline for its edge, its ends fully round.
private final class ComposerSuggestionCapsule: UIView {
    /// Clipped to the capsule, for the slots that scroll.
    let contentView = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.clipsToBounds = true
        contentView.backgroundColor = ComposerKeyboardColors.background
        contentView.layer.borderWidth = 1 / UIScreen.main.scale
        addSubview(contentView)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (capsule: Self, _) in capsule.setNeedsLayout() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        contentView.frame = bounds
        contentView.layer.cornerRadius = bounds.height / 2
        contentView.layer.cornerCurve = .continuous
        contentView.layer.borderColor = ComposerKeyboardColors.rim.resolvedColor(with: traitCollection).cgColor
    }
}
