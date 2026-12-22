import UIKit

/// Open in Reader from the player: the player leaves, then the book comes up (the owner's
/// request: one leaving and one coming, each seen for what it is, with no pause between). A
/// picture of the player slides off the window, and as its last part goes, the reader's page
/// rises.
///
/// The reader itself can't come up until the system has let go of the player's sheet, which
/// takes it about 0.3 s even with no animation (measured, iOS 27.0), later than the page
/// begins to rise. So a blank page in the reader's color rises first, over everything in the
/// window; the reader comes with no animation as soon as the sheet is gone, and its cover is
/// put on the very same move, under the page (`readerCame`). Once its text is laid out the page
/// fades, and the text rides the rest of the way up. What the reader covers is drawn behind it
/// meanwhile by a picture (`readerComing`): the system takes the real one off the window.
///
/// With cross-fades preferred nothing slides: the player fades out, then the page in.
final class ReaderRise: UIView {
    /// The player's way off the screen: about as long as the system's own slide shows of
    /// itself, enough to see it go.
    static let leaving: TimeInterval = 0.3
    /// When the page begins to rise: the player has about a tenth of its way to go, and the
    /// page starts slowly, so the two never cross and what was under the player shows for a
    /// moment. Begun together the two read as one blur (the owner: "too fast"); begun once the
    /// system was done with the sheet, there was a pause.
    static let pause: TimeInterval = 0.26
    /// The page's rise, as long as the system's cover takes: slow at first and long in
    /// landing, so the reader's text, ready about halfway, is seen coming up.
    static let rising: TimeInterval = 0.5
    private static let fade: TimeInterval = 0.12
    /// How long the page waits for the reader's text once the reader is there (a chapter slow
    /// to come, or a book that can't be opened, then shows as the reader shows it), and for a
    /// reader that never comes.
    static let textLimit: TimeInterval = 0.4
    static let readerLimit: TimeInterval = 1.5
    /// When the page is in its place.
    static let landing = pause + rising

    /// The page, which makes the move, and its color, which fades away. Apart, since with
    /// cross-fades the move is a fade too: on one layer, the move took over again once the
    /// shorter fade was done and covered the text it had uncovered.
    private let page = UIView()
    private let blank = UIView()
    private var backdrop: UIView?
    private var began = CACurrentMediaTime()
    private let fades: Bool
    /// The page is fading, or gone, uncovering the reader.
    private(set) var isUncovering = false

    init(fades: Bool = UIAccessibility.prefersCrossFadeTransitions) {
        self.fades = fades
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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
        page.frame = bounds
        blank.frame = bounds
        blank.backgroundColor = color
        page.addSubview(blank)
        for view in [dimming, page, blank] { view.autoresizingMask = [.flexibleWidth, .flexibleHeight] }
        addSubview(dimming)
        addSubview(picture)
        addSubview(page)
        window.addSubview(self)

        page.isHidden = true
        let leave = UIViewPropertyAnimator(
            duration: Self.leaving, controlPoint1: CGPoint(x: 0.35, y: 0.1), controlPoint2: CGPoint(x: 0.75, y: 0.9)
        ) { [fades, bounds] in
            dimming.alpha = 0
            if fades { picture.alpha = 0 } else { picture.frame.origin.y = bounds.maxY }
        }
        leave.startAnimation()
        Task {
            // Timed from the frame that shows the player on its way: a slow one would eat into
            // the player's lead.
            await DisplayFrame.next()
            began = CACurrentMediaTime()
            page.isHidden = false
            rise(page.layer)
        }
        uncover(after: Self.readerLimit)
    }

    /// Puts `layer` on the page's move, wherever it is by now: the same animation, begun at the
    /// same time. The layer itself stands at its place, where the move ends.
    private func rise(_ layer: CALayer) {
        let move = CABasicAnimation(keyPath: fades ? "opacity" : "transform.translation.y")
        move.fromValue = fades ? 0 : bounds.height
        move.toValue = fades ? 1 : 0
        move.beginTime = layer.convertTime(began + Self.pause, from: nil)
        move.duration = Self.rising
        move.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0.2, 0.3, 1)
        move.fillMode = .backwards
        layer.add(move, forKey: "readerRise")
    }

    /// The reader is about to come, the sheet gone: what is on screen now stays behind it as a
    /// picture until the page has landed.
    func readerComing() {
        guard backdrop == nil, let window, let top = Self.top(of: window),
              let picture = top.view.snapshotView(afterScreenUpdates: false)
        else { return }
        picture.frame = top.view.convert(top.view.bounds, to: window)
        picture.accessibilityElementsHidden = true
        backdrop = picture
        window.insertSubview(picture, belowSubview: self)
    }

    /// The reader's cover is in the window: it rises with the page.
    func readerCame() {
        if let window, var cover = Self.top(of: window)?.presentationController?.containerView {
            while let above = cover.superview, above !== window { cover = above }
            if let backdrop { window.insertSubview(backdrop, belowSubview: cover) }
            rise(cover.layer)
        }
        uncover(after: Self.textLimit)
    }

    /// The reader's text is laid out: on screen a frame on.
    func textShown() {
        Task {
            await DisplayFrame.next()
            uncover(after: 0)
        }
    }

    /// The page fades away, uncovering the reader; once it has landed, everything here goes.
    private func uncover(after delay: TimeInterval) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !isUncovering else { return }
            isUncovering = true
            UIView.animate(withDuration: Self.fade) { self.blank.alpha = 0 }
            let left = max(began + Self.landing - CACurrentMediaTime(), Self.fade)
            try? await Task.sleep(for: .seconds(left))
            backdrop?.removeFromSuperview()
            removeFromSuperview()
        }
    }

    /// The view controller on top of `window`'s, one on its way out not counted.
    private static func top(of window: UIWindow) -> UIViewController? {
        var top = window.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}
