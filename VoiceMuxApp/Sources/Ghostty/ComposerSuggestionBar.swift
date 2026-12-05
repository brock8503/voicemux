import UIKit

/// The spelling choices for a tapped word, as a row on top of the keyboard that passes for the keyboard's own
/// predictive row: the keyboard's material and top corners, so the row and the keys read as one panel, slots a
/// third of the keyboard wide split by hairlines, the best guess on a key's colour. More than three scroll
/// sideways under the finger, the next peeking in at the edge, so the row is never wider than the keyboard.
final class ComposerSuggestionBar: UIInputView {
    /// The predictive row's height.
    static let height: CGFloat = 44
    /// Three slots fill the keyboard's width. With more suggestions than that, slightly narrower ones let the
    /// fourth peek in at the edge, so it's plain the row scrolls.
    static let slotsAcross: CGFloat = 3
    static let slotsAcrossWithMore: CGFloat = 3.6
    /// How far the backdrop reaches down behind the keyboard: past its rounded top corners.
    static let backdropOverhang: CGFloat = 30

    private let backdrop = ComposerKeyboardBackdrop()
    private let scrollView = UIScrollView()
    private var buttons: [UIButton] = []
    private var dividers: [UIView] = []
    private var onPick: ((String) -> Void)?

    init(identifier: String) {
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: Self.height), inputViewStyle: .default)
        allowsSelfSizing = true
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
        // The backdrop reaches down behind the keyboard, which draws over it, to fill in beside the keyboard's
        // rounded top corners.
        clipsToBounds = false
        addSubview(backdrop)
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = false
        scrollView.decelerationRate = .normal
        addSubview(scrollView)
        accessibilityIdentifier = identifier
        accessibilityLabel = "Spelling suggestions"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Shows `guesses`, best first, and calls `onPick` with the one tapped.
    func show(_ guesses: [String], for word: String, identifier: String, onPick: @escaping (String) -> Void) {
        self.onPick = onPick
        accessibilityLabel = "Spelling suggestions for \(word)"
        buttons.forEach { $0.removeFromSuperview() }
        dividers.forEach { $0.removeFromSuperview() }
        buttons = guesses.enumerated().map { index, guess in
            var configuration = UIButton.Configuration.plain()
            configuration.title = guess
            configuration.baseForegroundColor = Self.ink
            configuration.titleLineBreakMode = .byTruncatingMiddle
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                attributes.font = UIFont.systemFont(ofSize: 17)
                return attributes
            }
            if index == 0 {
                configuration.background.backgroundColor = Self.highlight
                configuration.background.cornerRadius = 9
            }
            let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
                self?.onPick?(guess)
            })
            button.accessibilityLabel = "Replace with \(guess)"
            button.accessibilityIdentifier = "\(identifier).guess.\(index)"
            scrollView.addSubview(button)
            return button
        }
        dividers = (0..<max(0, guesses.count - 1)).map { _ in
            let divider = UIView()
            divider.backgroundColor = Self.divider
            scrollView.addSubview(divider)
            return divider
        }
        scrollView.contentOffset = .zero
        setNeedsLayout()
    }

    /// The predictive row's words: the label a little softened, as the keyboard draws them.
    private static let ink = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.82) : UIColor(white: 0, alpha: 0.76)
    }

    /// The predictive row's hairlines between slots.
    private static let divider = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.14) : UIColor(white: 0, alpha: 0.08)
    }

    /// The best guess's slot: a key's colour on the keyboard's material, as the keyboard marks its own.
    private static let highlight = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.16) : .white
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        backdrop.frame = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height + Self.backdropOverhang)
        backdrop.solidHeight = bounds.height
        scrollView.frame = bounds
        let across = buttons.count > Int(Self.slotsAcross) ? Self.slotsAcrossWithMore : Self.slotsAcross
        let slot = (bounds.width / across).rounded(.down)
        for (index, button) in buttons.enumerated() {
            button.frame = CGRect(x: CGFloat(index) * slot, y: 0, width: slot, height: bounds.height)
                .insetBy(dx: 4, dy: 5)
        }
        let dividerHeight: CGFloat = 24
        for (index, divider) in dividers.enumerated() {
            divider.frame = CGRect(
                x: CGFloat(index + 1) * slot - 0.5, y: ((bounds.height - dividerHeight) / 2).rounded(),
                width: 1, height: dividerHeight
            )
        }
        scrollView.contentSize = CGSize(width: slot * CGFloat(buttons.count), height: bounds.height)
    }

    /// Whether more suggestions lie past the right edge, for the tests.
    var scrollsSideways: Bool { scrollView.contentSize.width > bounds.width + 1 }
}

/// The keyboard's own material, for a row standing on the keyboard: iOS 26 draws an input accessory with no
/// backdrop. The keyboard is a tint over a blur of what's behind it, measured off the system keyboard over black
/// and over white: light is 72.5% of 215,218,222, dark 83% of 28,28,29. The ultra-thin blur under this tint greys
/// what's behind a little on its own, so the tint is set off by that, measured over Latte and Dracula, and over the
/// same terminal the row and the keys come out the same colour. Its top corners are the keyboard's. Below
/// `solidHeight` it fades out behind the keyboard, filling in beside the keyboard's own rounded corners without
/// leaving an edge through the keyboard's glass.
final class ComposerKeyboardBackdrop: UIView {
    static let cornerRadius: CGFloat = 27.5

    static let tintColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 24.4 / 255, green: 25.6 / 255, blue: 30.2 / 255, alpha: 0.83)
            : UIColor(red: 220.6 / 255, green: 222.1 / 255, blue: 228.9 / 255, alpha: 0.725)
    }

    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
    private let tint = UIView()
    private let fade = CAGradientLayer()
    var solidHeight: CGFloat = 0 { didSet { setNeedsLayout() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        layer.cornerRadius = Self.cornerRadius
        layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        clipsToBounds = true
        tint.backgroundColor = Self.tintColor
        fade.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
        tint.layer.mask = fade
        addSubview(blur)
        addSubview(tint)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        blur.frame = bounds
        tint.frame = bounds
        let height = max(bounds.height, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = tint.bounds
        fade.locations = [0, NSNumber(value: Double(min(solidHeight, height) / height)), 1]
        CATransaction.commit()
    }
}
