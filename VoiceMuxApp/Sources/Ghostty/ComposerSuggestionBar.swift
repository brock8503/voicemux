import UIKit

/// The spelling choices for a tapped word, as a row on top of the keyboard like the keyboard's own suggestion
/// row: in the keyboard's material, slots a third of the keyboard wide split by hairlines, the best guess
/// highlighted. More than three scroll sideways, the next peeking in under a fade at the edge, so the row is
/// never wider than the keyboard.
final class ComposerSuggestionBar: UIInputView {
    static let height: CGFloat = 46
    /// Three slots fill the keyboard's width. With more suggestions than that, slightly narrower ones let the
    /// fourth peek in at the edge, so it's plain the row scrolls.
    static let slotsAcross: CGFloat = 3
    static let slotsAcrossWithMore: CGFloat = 3.6

    private let scrollView = UIScrollView()
    private let fade = CAGradientLayer()
    private var buttons: [UIButton] = []
    private var dividers: [UIView] = []
    private var onPick: ((String) -> Void)?

    init(identifier: String) {
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: Self.height), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = false
        scrollView.delegate = self
        addSubview(scrollView)
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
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
            configuration.baseForegroundColor = .label
            configuration.titleLineBreakMode = .byTruncatingMiddle
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                attributes.font = UIFont.systemFont(ofSize: 17)
                return attributes
            }
            if index == 0 {
                configuration.background.backgroundColor = Self.highlight
                configuration.background.cornerRadius = 7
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
            divider.backgroundColor = .separator
            scrollView.addSubview(divider)
            return divider
        }
        scrollView.contentOffset = .zero
        setNeedsLayout()
    }

    /// The best guess's slot: a key's colour on the keyboard's material, as the keyboard marks its own.
    private static let highlight = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.22) : .white
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scrollView.frame = bounds
        let across = buttons.count > Int(Self.slotsAcross) ? Self.slotsAcrossWithMore : Self.slotsAcross
        let slot = (bounds.width / across).rounded(.down)
        for (index, button) in buttons.enumerated() {
            button.frame = CGRect(x: CGFloat(index) * slot, y: 0, width: slot, height: bounds.height)
                .insetBy(dx: 3, dy: 5)
        }
        for (index, divider) in dividers.enumerated() {
            divider.frame = CGRect(x: CGFloat(index + 1) * slot - 0.25, y: 12, width: 0.5, height: bounds.height - 24)
        }
        scrollView.contentSize = CGSize(width: slot * CGFloat(buttons.count), height: bounds.height)
        updateFade()
    }

    /// A fade at an edge with more suggestions past it.
    private func updateFade() {
        let width = max(bounds.width, 1)
        let more = scrollView.contentSize.width - width - scrollView.contentOffset.x > 1
        let earlier = scrollView.contentOffset.x > 1
        guard more || earlier else {
            scrollView.layer.mask = nil
            return
        }
        let edge = min(0.08, 22 / width)
        fade.frame = scrollView.bounds
        fade.colors = [
            UIColor.black.withAlphaComponent(earlier ? 0 : 1).cgColor, UIColor.black.cgColor,
            UIColor.black.cgColor, UIColor.black.withAlphaComponent(more ? 0 : 1).cgColor,
        ]
        fade.locations = [0, NSNumber(value: Double(edge)), NSNumber(value: Double(1 - edge)), 1]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        scrollView.layer.mask = fade
        CATransaction.commit()
    }

    /// Whether more suggestions lie past the right edge, for the tests.
    var scrollsSideways: Bool { scrollView.contentSize.width > bounds.width + 1 }
}

extension ComposerSuggestionBar: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateFade()
    }
}
