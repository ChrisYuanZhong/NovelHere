import UIKit

/// Open in Reader from the player: a page in the reader's color rises over the window as a
/// picture of the player slides off it, both at once (the owner's request). The reader itself
/// can't come up until the system has let go of the player's sheet, which takes it about 0.3 s
/// even with no animation (measured, iOS 27.0, and no quicker asked of UIKit directly). So
/// both views here are stand-ins, over everything in the window: the sheet, hidden, is
/// dismissed under them (`PlayerSheetReveal.slideAway`), the reader comes with no animation as
/// soon as the sheet is gone, and the page fades into it once its text shows.
///
/// With cross-fades preferred nothing slides: the player fades out and the page in.
final class ReaderRise: UIView {
    /// Both moves, on one curve: quick off the mark (the player is gone in about a third of
    /// it) and landing exactly, about as the reader's text is ready. A spring's tail left the
    /// page a few points short then, a strip of the text showing above it.
    static let duration: TimeInterval = 0.38
    private static let fade: TimeInterval = 0.12
    /// When the page covers all but the last few points of the screen.
    private static let covering: TimeInterval = 0.3
    /// How long the page waits for the reader's text once the reader is there (a chapter slow
    /// to come, or a book that can't be opened, then shows as the reader shows it), and for a
    /// reader that never comes.
    static let textLimit: TimeInterval = 0.4
    static let readerLimit: TimeInterval = 1.5

    private var began: CFTimeInterval = 0
    private var pageColor: UIColor?
    private(set) var isLeaving = false

    /// Over `window`, the player's `picture` where the sheet is drawn, on the `shade` the
    /// sheet's dimming left, and a page of `color` below the screen.
    func begin(in window: UIWindow, picture: UIView, shade: UIColor?, page color: UIColor) {
        frame = window.bounds
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        accessibilityElementsHidden = true
        // The reader's cover is added to the window after this, and comes under it.
        layer.zPosition = 1
        let dimming = UIView(frame: bounds)
        dimming.backgroundColor = shade
        let page = UIView(frame: bounds)
        page.backgroundColor = color
        for view in [dimming, page] { view.autoresizingMask = [.flexibleWidth, .flexibleHeight] }
        addSubview(dimming)
        addSubview(picture)
        addSubview(page)
        window.addSubview(self)

        let below = bounds.maxY
        let fades = UIAccessibility.prefersCrossFadeTransitions
        if fades { page.alpha = 0 } else { page.frame.origin.y = below }
        pageColor = color
        began = CACurrentMediaTime()
        let moves = UIViewPropertyAnimator(
            duration: Self.duration, controlPoint1: CGPoint(x: 0.3, y: 0.4), controlPoint2: CGPoint(x: 0.2, y: 1)
        ) {
            dimming.alpha = 0
            if fades {
                picture.alpha = 0
                page.alpha = 1
            } else {
                picture.frame.origin.y = below
                page.frame.origin.y = 0
            }
        }
        moves.startAnimation()
        leave(after: Self.readerLimit)
    }

    /// Waits until the page covers the screen, for a reader on screen whose book is replaced
    /// under it: its sheet can be gone in half that, and the old text went from above the
    /// page while it still rose.
    func covers() async {
        try? await Task.sleep(for: .seconds(max(began + Self.covering - CACurrentMediaTime(), 0)))
    }

    /// The reader is under the page, which may have a few points to go: what is above it goes
    /// the page's color, or a strip of the reader's text shows there.
    func readerCame() {
        backgroundColor = pageColor
        leave(after: Self.textLimit)
    }

    /// The reader's text is laid out: on screen a frame on.
    func textShown() {
        Task {
            await DisplayFrame.next()
            leave(after: 0)
        }
    }

    /// The page fades away, uncovering what is under it, once it has landed.
    private func leave(after delay: TimeInterval) {
        let landed = began + Self.duration - CACurrentMediaTime()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(delay, landed, 0)))
            guard let self, !isLeaving else { return }
            isLeaving = true
            isUserInteractionEnabled = false
            UIView.animate(withDuration: Self.fade) {
                self.alpha = 0
            } completion: { _ in
                self.removeFromSuperview()
            }
        }
    }
}
