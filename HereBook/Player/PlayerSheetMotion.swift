import OSLog
import QuartzCore
import SwiftUI
import UIKit

/// The sheet's height as drawn while the system moves it on its own: let go between its
/// heights, the system sets the sheet's layout height to the one it settles at, at once (all
/// the app's layout sees), and animates the drawn height there in a spring of its own on the
/// sheet's layers (logged in the simulator, iOS 27.2: a `CASpringAnimation` of
/// `bounds.size`, additive, from the height let go at to the final one; mass 1, stiffness
/// 333, damping 29.2, the finger's speed as its initial velocity; begun once the update that
/// reported the release has been committed). While it runs, a display link reads that spring
/// at each frame and reports the height the sheet will be drawn at when the frame shows
/// (decision 76): the layout then goes with the sheet itself, frame by frame, however late
/// the spring began or the app draws.
@MainActor
final class PlayerSheetMotion {
    /// A view inside the sheet, under every view the system resizes.
    fileprivate weak var marker: UIView?
    private var link: CADisplayLink?
    private var onFrame: ((CGFloat?) -> Void)?

    /// An animation of the sheet not begun yet begins once the update that added it (the one
    /// that reported the release) is committed, and is first drawn a frame later at the
    /// earliest (the app draws at most 60 frames a second on an iPhone); a frame read before
    /// then reads it one frame in, so what is committed with the release is not a frame
    /// behind the sheet's first one. (Over the reader, whose update at the release is long,
    /// the sheet's first frame was drawn some 25 ms in, 60 to 80 points along on a fast
    /// flick.)
    static let firstFrame: CFTimeInterval = 1.0 / 60

    /// How far the sheet's drawn height is from its layout height at `time` (a media time),
    /// while the system animates it; nil when nothing animates it then.
    func heightOffset(at time: CFTimeInterval) -> CGFloat? {
        var view = marker
        while let current = view, !(current is UIWindow) {
            if let offset = Self.heightOffset(of: current.layer, at: time) { return offset }
            view = current.superview
        }
        return nil
    }

    /// Whether the system is animating the sheet's height now (it was let go, or its height
    /// changed): what the layout follows is then the drawn height, frame by frame.
    var isAnimatingHeight: Bool {
        heightOffset(at: CACurrentMediaTime()) != nil
    }

    /// Calls `onFrame` at every frame from now with the sheet's height offset at the time the
    /// frame will show, until the system's animation is over (then once with nil) or `stop()`.
    func follow(_ onFrame: @escaping (CGFloat?) -> Void) {
        self.onFrame = onFrame
        guard link == nil else { return }
        let link = CADisplayLink(target: DisplayLinkTarget(self), selector: #selector(DisplayLinkTarget.fire))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
        onFrame = nil
    }

    fileprivate func frame(_ link: CADisplayLink) {
        let offset = heightOffset(at: link.targetTimestamp)
        let onFrame = onFrame
        if offset == nil { stop() }
        onFrame?(offset)
    }

    /// The offset `layer`'s height animations give it at `time`, or nil with none running.
    private static func heightOffset(of layer: CALayer, at time: CFTimeInterval) -> CGFloat? {
        let local = layer.convertTime(time, from: nil)
        var height = layer.bounds.height
        var animated = false
        for key in layer.animationKeys() ?? [] {
            guard let animation = layer.animation(forKey: key) as? CABasicAnimation,
                  let component = Self.heightComponent(animation.keyPath) else { continue }
            // Not begun yet: read a frame in (`firstFrame`).
            let elapsed = animation.beginTime > 0 ? local - animation.beginTime : Self.firstFrame
            // Done: the layer is at its model value.
            guard elapsed < (animation.duration > 0 ? animation.duration : 0.25) else { continue }
            let from = Self.height(animation.fromValue, component)
            let to = Self.height(animation.toValue, component) ?? (animation.isAdditive ? 0 : layer.bounds.height)
            let value: CGFloat
            if let spring = animation as? CASpringAnimation, let from {
                let remaining = SheetSpring(spring).remaining(after: max(elapsed, 0))
                value = to + (from - to) * remaining
            } else if let presented = layer.presentation()?.bounds.height {
                // Not a spring: as drawn now.
                return presented - layer.bounds.height
            } else {
                continue
            }
            height = animation.isAdditive ? height + value : value
            animated = true
        }
        return animated ? height - layer.bounds.height : nil
    }

    private enum Component { case size, rect }

    private static func heightComponent(_ keyPath: String?) -> Component? {
        switch keyPath {
        case "bounds.size": .size
        case "bounds": .rect
        default: nil
        }
    }

    private static func height(_ value: Any?, _ component: Component) -> CGFloat? {
        guard let value = value as? NSValue else { return nil }
        switch component {
        case .size: return value.cgSizeValue.height
        case .rect: return value.cgRectValue.height
        }
    }
}

/// A spring's share of its way still to go after a time (1 at the start, 0 at rest), as
/// Core Animation runs a `CASpringAnimation`: a damped oscillator of its mass, stiffness and
/// damping, starting with its initial velocity toward its end (in lengths of the way a
/// second).
struct SheetSpring: Equatable {
    var mass: CGFloat
    var stiffness: CGFloat
    var damping: CGFloat
    var initialVelocity: CGFloat

    init(mass: CGFloat, stiffness: CGFloat, damping: CGFloat, initialVelocity: CGFloat) {
        self.mass = mass
        self.stiffness = stiffness
        self.damping = damping
        self.initialVelocity = initialVelocity
    }

    init(_ animation: CASpringAnimation) {
        self.init(
            mass: animation.mass, stiffness: animation.stiffness, damping: animation.damping,
            initialVelocity: animation.initialVelocity)
    }

    func remaining(after time: CGFloat) -> CGFloat {
        guard mass > 0, stiffness > 0, time > 0 else { return 1 }
        let omega = (stiffness / mass).squareRoot()
        let zeta = damping / (2 * (stiffness * mass).squareRoot())
        // x(0) = 1, x'(0) = -v0.
        let v0 = initialVelocity
        if abs(zeta - 1) < 1e-6 {
            return exp(-omega * time) * (1 + (omega - v0) * time)
        } else if zeta < 1 {
            let omegaD = omega * (1 - zeta * zeta).squareRoot()
            let b = (zeta * omega - v0) / omegaD
            return exp(-zeta * omega * time) * (cos(omegaD * time) + b * sin(omegaD * time))
        } else {
            let root = omega * (zeta * zeta - 1).squareRoot()
            let r1 = -zeta * omega + root
            let r2 = -zeta * omega - root
            // x = c1 e^(r1 t) + c2 e^(r2 t), c1 + c2 = 1, r1 c1 + r2 c2 = -v0.
            let c1 = (-v0 - r2) / (r1 - r2)
            let c2 = 1 - c1
            return c1 * exp(r1 * time) + c2 * exp(r2 * time)
        }
    }
}

private final class DisplayLinkTarget: NSObject {
    weak var motion: PlayerSheetMotion?

    init(_ motion: PlayerSheetMotion) {
        self.motion = motion
    }

    @objc func fire(_ link: CADisplayLink) {
        MainActor.assumeIsolated {
            guard let motion else {
                link.invalidate()
                return
            }
            motion.frame(link)
        }
    }
}

/// Puts `PlayerSheetMotion`'s marker in the sheet: a plain view, untouchable and hidden from
/// VoiceOver.
struct PlayerSheetMarker: UIViewRepresentable {
    let motion: PlayerSheetMotion
    var reveal: PlayerSheetReveal?

    func makeUIView(context: Context) -> UIView {
        let view = PlayerSheetMarkerView()
        view.reveal = reveal
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.accessibilityElementsHidden = true
        motion.marker = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        motion.marker = uiView
        (uiView as? PlayerSheetMarkerView)?.reveal = reveal
    }
}

/// The marker hands the sheet's controller to `reveal` as the sheet is added to the window.
private final class PlayerSheetMarkerView: UIView {
    weak var reveal: PlayerSheetReveal?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, let reveal else { return }
        var responder = next
        while let current = responder, !(current is UIViewController) { responder = current.next }
        guard let controller = responder as? UIViewController else { return }
        reveal.sheetAdded(controller)
    }
}

/// The player sheet a pull presents, unseen until the pull's panel under it goes (decision
/// 82). At compact the sheet's glass is see-through: a frame drawing it over the panel, the
/// panel's glass and player blurred in its own, flashed lighter (measured, iOS 27.2: 81
/// levels of 255 for a frame, where the panel and the sheet each show 57); a frame drawing
/// neither shows the bare reader. Hidden as it is added, the sheet is shown in the update
/// that removes the panel. It is the presentation's container that is hidden: the system
/// sets the sheet's own view back to opaque as a presentation with no animation ends.
///
/// The dimming goes with it. Over the tab view the system dims the presenter from a view of
/// its own beside it, over everything the presenter draws, the panel included: shown with the
/// sheet, it dimmed the panel's last frame (measured, iOS 27.2: the screen at about half its
/// levels for a frame). It is hidden with the sheet and shown with it.
///
/// Closing runs the other way (the owner's request): the sheet goes hidden in the update that
/// shows the panel where it is drawn, and the panel shrinks back into its source while the
/// sheet is dismissed unseen; it stays hidden while it goes. A swipe down that lets the sheet
/// go for good is reported with where the sheet is drawn then (`onSwipedAway`), just after
/// SwiftUI has reported the dismissal: the system's dismissal goes on, hidden, under the
/// panel.
@MainActor
final class PlayerSheetReveal: NSObject {
    /// Set as a pull presents the sheet: the sheet comes hidden.
    var isPending = false
    /// Whether a close may shrink the sheet into its source now: not while a page is pushed in
    /// the sheet's stack (the panel holds the player's first page).
    var canCollapse = true
    /// A swipe down let the sheet go: its frame as drawn then, in window points. Returns
    /// whether the sheet closes into its source (`closeIntoPanel`); otherwise the system's
    /// dismissal goes on as it is.
    var onSwipedAway: ((CGRect) -> Bool)?
    /// A swipe down is taking the sheet away (true), or it let go of that (false: the sheet
    /// stays, or slides away as the system dismisses it): over the tab view the mini player's
    /// content is hidden meanwhile, as under the panel it would close into.
    var onSwipeDismissing: ((Bool) -> Void)?
    private var hidden: [(view: UIView, opacity: Float)] = []
    private weak var controller: UIViewController?
    /// The sheet hides in the panel's next update (`panelShown`).
    private var hidesWithPanel = false
    /// The sheet is closing into its source: it stays hidden until it is gone.
    private var isClosing = false
    private var watchesDismissal = false
    private let watchedGestures = NSHashTable<UIGestureRecognizer>.weakObjects()
    #if DEBUG
    private static let logger = Logger(subsystem: "com.chriszhong.HereBook", category: "Pull")
    #endif

    fileprivate func sheetAdded(_ controller: UIViewController) {
        // A sheet that closed into its source left hidden: those views are gone.
        isClosing = false
        hidesWithPanel = false
        restore()
        self.controller = controller
        watchSwipes(controller)
        guard isPending else { return }
        isPending = false
        hide()
    }

    private func hide() {
        guard hidden.isEmpty, let controller, let container = controller.presentationController?.containerView else {
            return
        }
        var views = [container]
        if let presenter = controller.presentingViewController?.view, let parent = presenter.superview {
            views += parent.subviews.filter {
                $0 !== presenter && String(describing: type(of: $0)).contains("Dimming")
            }
        }
        hidden = views.map { ($0, $0.layer.opacity) }
        #if DEBUG
        Self.logger.debug("Sheet hidden: \(views.map { String(describing: type(of: $0)) }.joined(separator: ", "), privacy: .public)")
        #endif
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for view in views { view.layer.opacity = 0 }
        CATransaction.commit()
    }

    /// Shows the sheet and its dimming, if they are hidden (not while the sheet closes).
    func show() {
        guard !isClosing else { return }
        restore()
    }

    private func restore() {
        guard !hidden.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (view, opacity) in hidden { view.layer.opacity = opacity }
        CATransaction.commit()
        hidden = []
    }

    /// The sheet closes into its source: it goes hidden in the update that shows the panel.
    func closeIntoPanel() {
        isClosing = true
        hidesWithPanel = true
    }

    /// The panel's update that shows it (`PlayerPullPanel`).
    func panelShown() {
        guard hidesWithPanel else { return }
        hidesWithPanel = false
        hide()
    }

    /// The sheet's dismissal is over (as SwiftUI reports it: for a swipe, as the finger lets
    /// it go, before it has slid away): what was hidden shows again, unless the sheet closed
    /// into its source, whose views stay hidden while they leave (shown again as the next
    /// sheet comes).
    func sheetGone() {
        isPending = false
        watchesDismissal = false
        if !isClosing { restore() }
    }

    // MARK: Swipe down

    /// Follows the sheet's own pan gestures (the system's, on the sheet and the views it sits
    /// in), to learn when one starts the sheet's dismissal.
    private func watchSwipes(_ controller: UIViewController) {
        let container = controller.presentationController?.containerView
        var view = controller.presentationController?.presentedView
        while let current = view {
            for gesture in current.gestureRecognizers ?? [] where gesture is UIPanGestureRecognizer {
                guard !watchedGestures.contains(gesture) else { continue }
                watchedGestures.add(gesture)
                gesture.addTarget(self, action: #selector(sheetPanned))
            }
            if current === container { break }
            view = current.superview
        }
    }

    /// A pan of the sheet moved: once it is dismissing the sheet, the end of the finger's part
    /// of the dismissal is watched.
    @objc private func sheetPanned() {
        guard !watchesDismissal, !isClosing, let controller, controller.isBeingDismissed,
              let coordinator = controller.transitionCoordinator, coordinator.isInteractive
        else { return }
        watchesDismissal = true
        onSwipeDismissing?(true)
        coordinator.notifyWhenInteractionChanges { [weak self] context in
            let isCancelled = context.isCancelled
            MainActor.assumeIsolated { self?.swipeEnded(isCancelled: isCancelled) }
        }
    }

    private func swipeEnded(isCancelled: Bool) {
        watchesDismissal = false
        let frame = drawnSheetFrame
        #if DEBUG
        Self.logger.debug(
            "Swipe down ended: canceled \(isCancelled), frame \(frame.map { String(describing: $0) } ?? "–", privacy: .public)")
        #endif
        // The presenter calls `closeIntoPanel` if it closes the sheet into its source.
        guard !isCancelled, canCollapse, let frame, onSwipedAway?(frame) == true else {
            onSwipeDismissing?(false)
            return
        }
    }

    /// The sheet's frame as drawn now, in window points.
    private var drawnSheetFrame: CGRect? {
        guard let view = controller?.presentationController?.presentedView, let window = view.window,
              let layer = view.layer.presentation(), let windowLayer = window.layer.presentation()
        else { return nil }
        return layer.convert(layer.bounds, to: windowLayer)
    }
}
