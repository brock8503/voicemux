import UIKit

/// The thin bar at the screen's foot that shows where a wide terminal's window is panned to while it moves, as
/// iOS's own scroll indicators do: a track the width of the screen and a thumb over the part the window shows.
/// It never takes touches.
final class GhosttyHorizontalPanIndicatorView: UIView {
    /// How long the bar stays after the pan last changed.
    static let fadeDelay: TimeInterval = 0.8
    /// How long the bar takes to fade away once it is due.
    static let fadeDuration: TimeInterval = 0.3
    static let trackHeight: CGFloat = 2
    static var height: CGFloat { trackHeight }

    /// The thumb over the part of the track, from 0 to 1, the window shows.
    static func thumbFrame(track: CGRect, shown: ClosedRange<CGFloat>) -> CGRect {
        CGRect(
            x: track.minX + track.width * shown.lowerBound,
            y: track.minY,
            width: track.width * (shown.upperBound - shown.lowerBound),
            height: track.height
        )
    }

    private let trackLayer = CALayer()
    private let thumbLayer = CALayer()
    private var shown: ClosedRange<CGFloat> = 0...1
    private var fadeWork: DispatchWorkItem?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
        alpha = 0
        layer.addSublayer(trackLayer)
        layer.addSublayer(thumbLayer)
        trackLayer.cornerRadius = Self.trackHeight / 2
        thumbLayer.cornerRadius = Self.trackHeight / 2
        updateColors()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in view.updateColors() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Shows the bar at full opacity for this part of the window, and fades it after the delay.
    func show(shown: ClosedRange<CGFloat>) {
        self.shown = shown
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
        guard !isHidden || fadeWork != nil else { return }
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
#endif
    }

    /// The keyboard chrome's ink and hairline, light on a dark theme and dark on a light one, so it reads on both.
    private func updateColors() {
        trackLayer.backgroundColor = ComposerKeyboardColors.hairline.resolvedColor(with: traitCollection).cgColor
        thumbLayer.backgroundColor = ComposerKeyboardColors.ink.withAlphaComponent(0.6).resolvedColor(with: traitCollection).cgColor
    }
}
