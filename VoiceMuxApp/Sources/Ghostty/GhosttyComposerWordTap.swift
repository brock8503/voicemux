import UIKit.UIGestureRecognizerSubclass

/// Takes a quick tap on the word the spelling row already offers: that row is the tap's answer, and left to the text
/// view the tap lands on its caret, where iOS shows its edit menu over the row. Every other touch goes on as before:
/// it fails at once off that word's letters, on a double tap that didn't start here, on a drag, or once the touch
/// outlasts a tap, so a press or a double tap still gets iOS's menu, and the text view's own gestures only wait
/// while a touch on that word might be a tap.
final class ComposerCaretTapRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    /// Longer than this is a press.
    static let quickTap: TimeInterval = 0.35
    /// A finger moving farther than this is a drag.
    static let slop: CGFloat = 10
    /// The word the row offers, if it shows.
    private let offeredWord: () -> NSRange?
    /// How far past the word's letters a fingertip still counts as on it.
    static let reach = CGSize(width: 6, height: 12)
    private var start: CGPoint?
    /// Whether the last touch was taken: a quick next one on the word arrives as a second tap, and is taken too,
    /// for iOS's double tap never saw the first.
    private var tookLast = false
    /// Counts touches, so a timer left from one never fails the next.
    private var touchNumber = 0

    init(offeredWord: @escaping () -> NSRange?) {
        self.offeredWord = offeredWord
        super.init(target: nil, action: nil)
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        let follows = tookLast
        tookLast = false
        guard touches.count == 1, let touch = touches.first, touch.tapCount == 1 || follows,
              let textView = view as? UITextView, let word = offeredWord() else { return state = .failed }
        let point = touch.location(in: textView)
        guard Self.touch(at: point, isOn: word, in: textView) else { return state = .failed }
        start = point
        touchNumber += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.quickTap) { [weak self, touchNumber] in
            guard let self, self.touchNumber == touchNumber, self.start != nil, self.state == .possible else { return }
            self.state = .failed
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard let start, let point = touches.first?.location(in: view) else { return }
        if hypot(point.x - start.x, point.y - start.y) > Self.slop { state = .failed }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        if state == .possible {
            VoiceMuxLog.info(.app, "spelling.tapTaken")
            tookLast = true
            state = .ended
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        state = .failed
    }

    override func reset() {
        super.reset()
        start = nil
    }

    /// Every gesture of the text view waits on this one: its caret tap isn't a `UITapGestureRecognizer`. The wait
    /// is only ever for a touch on the offered word, and ends by `quickTap` or the first `slop` of a drag.
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy other: UIGestureRecognizer
    ) -> Bool {
        guard other !== self, let view, let otherView = other.view else { return false }
        return otherView.isDescendant(of: view)
    }

    static func install(on textView: UITextView, offeredWord: @escaping () -> NSRange?) {
        textView.addGestureRecognizer(ComposerCaretTapRecognizer(offeredWord: offeredWord))
    }

    /// Whether `point` lands on `word`'s letters, give or take `reach`. Not the closest caret position: iOS maps the
    /// empty space past a line's end to its last word, and a tap there means the end of the text.
    static func touch(at point: CGPoint, isOn word: NSRange, in textView: UITextView) -> Bool {
        guard let letters = lettersRect(of: word, in: textView) else { return false }
        return letters.insetBy(dx: -reach.width, dy: -reach.height).contains(point)
    }

    /// The bounds of `word`'s letters in `textView`, nil when the range isn't in its text.
    static func lettersRect(of word: NSRange, in textView: UITextView) -> CGRect? {
        guard let first = textView.position(from: textView.beginningOfDocument, offset: word.location),
              let last = textView.position(from: first, offset: word.length),
              let range = textView.textRange(from: first, to: last) else { return nil }
        let rects = textView.selectionRects(for: range).map(\.rect).filter { !$0.isEmpty }
        guard let head = rects.first else { return nil }
        return rects.dropFirst().reduce(head) { $0.union($1) }
    }
}

extension ComposerSpellingModel {
    /// The word the row offers choices for, while it shows: a tap on it has its answer.
    var offeredWord: NSRange? { choices?.misspelling.range }
}
