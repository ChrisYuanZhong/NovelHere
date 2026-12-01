import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Counts the fingers on the reading surface for auto-follow (requests-6 decision 48), and
/// takes no part in any gesture: on the surface controller's root view it sees the touches of
/// everything under it (the page view's drag and curl, the scrolling text, the taps, the
/// long-press), never cancels or delays them, never prevents another recognizer and is never
/// prevented, and fails once the last finger lifts. The bars, sheets and Back to Listening
/// Position are SwiftUI over the surface, not under it, so their taps are not counted.
final class SurfaceTouchRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    /// Fingers that came down, and fingers that lifted or were canceled.
    private let report: (_ began: Int, _ ended: Int) -> Void
    private var fingers = 0

    init(report: @escaping (_ began: Int, _ ended: Int) -> Void) {
        self.report = report
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        fingers += touches.count
        report(touches.count, 0)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        lift(touches.count)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        lift(touches.count)
    }

    private func lift(_ count: Int) {
        let lifted = min(count, fingers)
        fingers -= lifted
        if lifted > 0 { report(0, lifted) }
        if fingers == 0 { state = .failed }
    }

    /// Whatever ended the sequence, no finger counted here is still down.
    override func reset() {
        super.reset()
        if fingers > 0 { report(0, fingers) }
        fingers = 0
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }

    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}
