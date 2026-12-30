#if os(iOS)
import SwiftUI

/// A swipe down anywhere, also on the message box, puts the keyboard away.
/// The lists' own way needs something to scroll and a finger that reaches the keyboard. This one listens on the whole window, because a text field keeps touches to itself.
struct KeyboardSwipe: UIViewRepresentable {
    func makeUIView(context: Context) -> Listener { Listener() }
    func updateUIView(_ view: Listener, context: Context) {}

    final class Listener: UIView, UIGestureRecognizerDelegate {
        private lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(swiped))
        private var touchedAt: TimeInterval = 0, start: CGFloat = 0, isDone = false
        private weak var touch: UITouch?

        override func willMove(toWindow window: UIWindow?) {
            super.willMove(toWindow: window)
            pan.view?.removeGestureRecognizer(pan)
            isUserInteractionEnabled = false
            pan.maximumNumberOfTouches = 1
            pan.cancelsTouchesInView = false
            pan.delegate = self
            window?.addGestureRecognizer(pan)
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            (touchedAt, start, isDone) = (touch.timestamp, touch.location(in: nil).y, false)
            self.touch = touch
            return true
        }

        override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard recognizer === pan else { return super.gestureRecognizerShouldBegin(recognizer) }
            let speed = pan.velocity(in: nil)
            guard speed.y > 0, speed.y > abs(speed.x) * 1.2 else { return false }
            var here = touch?.view
            while let view = here {
                if let text = view as? UITextView {
                    // Holding first moves the cursor, selected words are being adjusted, and a long message scrolls back up.
                    let isHolding = (touch?.timestamp ?? 0) - touchedAt > 0.3
                    return !isHolding && text.selectedRange.length == 0 && text.contentOffset.y < 8 // 8 lines are a point or two taller than their box
                }
                here = view.superview
            }
            return true
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        @objc private func swiped() {
            // Counted from the first touch: a quick swipe can begin and end in one step.
            guard !isDone, [.began, .changed, .ended].contains(pan.state), pan.location(in: nil).y - start > 24 else { return }
            isDone = true
            window?.endEditing(true)
        }
    }
}
#endif
