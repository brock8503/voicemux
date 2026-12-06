import UIKit

/// The placeholder cells of a kitty picture whose upload never reached the terminal: tmux keeps a pane's
/// placeholder text but not its pictures, so a pane recaptured after a lost upload (tmux paused it) shows them
/// blank. Rows and columns are the viewport's.
struct GhosttyMissingImage: Equatable {
    let imageID: UInt32
    let row: Int
    let columns: Range<Int>
    let rowCount: Int
}

/// Says "Picture not received · run again" where a picture's placeholders are blank, centred in them, in the
/// theme's secondary text colour, so the blank space reads as a lost picture rather than a broken screen.
@MainActor
final class GhosttyMissingImageMarks {
    static let text = "Picture not received · run again"
    static let accessibilityIdentifier = "terminal.missingImage"

    private weak var host: UIView?
    /// Holds the labels: the surface view sets each of its sublayers to its own bounds (its renderer's), which a
    /// full-size container takes as it is, while the labels inside keep their frames.
    private var container: UIView?
    private var labels: [UILabel] = []
    private var shown: [CGRect] = []
    var color: UIColor = .secondaryLabel {
        didSet { labels.forEach { $0.textColor = color } }
    }

    init(host: UIView) {
        self.host = host
    }

    /// The box each picture takes, in the host's points, for cells `cellSize` big, with the viewport scrolled
    /// `scrolledRows` of a row past its top row (the scroll's cell offset), which draws every row that much higher.
    static func frames(of images: [GhosttyMissingImage], cellSize: CGSize, scrolledRows: Double = 0) -> [CGRect] {
        images.compactMap { image in
            guard !image.columns.isEmpty, image.rowCount > 0 else { return nil }
            return CGRect(
                x: CGFloat(image.columns.lowerBound) * cellSize.width,
                y: (CGFloat(image.row) - CGFloat(scrolledRows)) * cellSize.height,
                width: CGFloat(image.columns.count) * cellSize.width,
                height: CGFloat(image.rowCount) * cellSize.height
            )
        }
    }

    /// Whether any mark is on screen.
    var isShowing: Bool { !shown.isEmpty }

    /// Shows a mark centred in each of `frames`, and none elsewhere.
    func show(_ frames: [CGRect]) {
        guard frames != shown, let host else { return }
        shown = frames
        let container = container ?? {
            let view = UIView(frame: host.bounds)
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
            host.addSubview(view)
            self.container = view
            return view
        }()
        while labels.count > frames.count { labels.removeLast().removeFromSuperview() }
        while labels.count < frames.count {
            let label = UILabel()
            label.text = Self.text
            label.font = .preferredFont(forTextStyle: .caption2)
            label.adjustsFontForContentSizeCategory = true
            label.textAlignment = .center
            label.numberOfLines = 0
            label.textColor = color
            label.isUserInteractionEnabled = false
            label.accessibilityIdentifier = Self.accessibilityIdentifier
            container.addSubview(label)
            labels.append(label)
        }
        for (label, frame) in zip(labels, frames) {
            label.frame = frame.insetBy(dx: 4, dy: 0)
        }
    }
}
