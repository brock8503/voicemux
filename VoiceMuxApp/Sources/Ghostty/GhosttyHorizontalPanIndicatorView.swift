import UIKit

/// The thin bar over a wide terminal's bottom edge that shows where the window is panned to while it moves: a
/// track the width of the screen, a thumb over the part the window shows, and the terminal width setting at the
/// right end. It never takes touches.
final class GhosttyHorizontalPanIndicatorView: UIView {
    /// How long the bar stays after the pan last changed.
    static let fadeDelay: TimeInterval = 0.8
    /// How long the bar takes to fade away once it is due.
    static let fadeDuration: TimeInterval = 0.3
    static let trackHeight: CGFloat = 3
    static let labelHeight: CGFloat = 14
    static let labelGap: CGFloat = 4
    static var height: CGFloat { labelHeight + labelGap + trackHeight }

    /// The thumb over the part of the track, from 0 to 1, the window shows.
    static func thumbFrame(track: CGRect, shown: ClosedRange<CGFloat>) -> CGRect {
        CGRect(
            x: track.minX + track.width * shown.lowerBound,
            y: track.minY,
            width: track.width * (shown.upperBound - shown.lowerBound),
            height: track.height
        )
    }

    /// The terminal width setting as a whole percent, such as "150%".
    static func label(widthFactor: CGFloat) -> String {
        "\(Int((widthFactor * 100).rounded()))%"
    }

    private let trackLayer = CALayer()
    private let thumbLayer = CALayer()
    private let label = UILabel()
    private var shown: ClosedRange<CGFloat> = 0...1
    private var fadeWork: DispatchWorkItem?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
        alpha = 0
        layer.addSublayer(trackLayer)
        layer.addSublayer(thumbLayer)
        label.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        label.textAlignment = .right
        addSubview(label)
        trackLayer.cornerRadius = Self.trackHeight / 2
        thumbLayer.cornerRadius = Self.trackHeight / 2
        updateColors()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in view.updateColors() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Shows the bar at full opacity for this part of the window and this width, and fades it after the delay.
    func show(shown: ClosedRange<CGFloat>, widthFactor: CGFloat) {
        self.shown = shown
        label.text = Self.label(widthFactor: widthFactor)
        setNeedsLayout()
        layoutIfNeeded()
        fadeWork?.cancel()
        layer.removeAllAnimations()
        isHidden = false
        alpha = 1
        setAccessible(true)
        let work = DispatchWorkItem { [weak self] in self?.fade() }
        fadeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.fadeDelay, execute: work)
    }

    /// Takes the bar away at once, and stops any fade that is due.
    func dismiss() {
        fadeWork?.cancel()
        fadeWork = nil
        layer.removeAllAnimations()
        alpha = 0
        isHidden = true
        setAccessible(false)
    }

    private func fade() {
        fadeWork = nil
        UIView.animate(withDuration: Self.fadeDuration, delay: 0, options: [.beginFromCurrentState]) {
            self.alpha = 0
        } completion: { finished in
            guard finished else { return }
            self.isHidden = true
            self.setAccessible(false)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let track = CGRect(x: 0, y: bounds.height - Self.trackHeight, width: bounds.width, height: Self.trackHeight)
        label.frame = CGRect(x: 0, y: 0, width: bounds.width, height: Self.labelHeight)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackLayer.frame = track
        thumbLayer.frame = Self.thumbFrame(track: track, shown: shown)
        CATransaction.commit()
    }

    /// For UI tests: the bar is in the accessibility tree only while it shows. Debug builds only, as the screen's
    /// other probes; a bar that fades away is nothing for VoiceOver to land on.
    private func setAccessible(_ accessible: Bool) {
#if DEBUG
        isAccessibilityElement = accessible
        accessibilityIdentifier = accessible ? "terminal.pan.indicator" : nil
        accessibilityLabel = accessible ? "Terminal position" : nil
        accessibilityValue = accessible ? label.text : nil
#endif
    }

    /// Light ink on a dark theme and dark on a light one, as the composer's chrome, so it reads on both.
    private func updateColors() {
        let dark = traitCollection.userInterfaceStyle == .dark
        trackLayer.backgroundColor = (dark ? UIColor(white: 1, alpha: 0.16) : UIColor(white: 0, alpha: 0.14)).cgColor
        thumbLayer.backgroundColor = (dark ? UIColor(white: 1, alpha: 0.7) : UIColor(white: 0, alpha: 0.55)).cgColor
        label.textColor = dark ? UIColor(white: 1, alpha: 0.7) : UIColor(white: 0, alpha: 0.6)
    }
}
