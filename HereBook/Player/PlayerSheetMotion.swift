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
    /// The sheet's glass as UIKit draws it now (`SheetOutline`).
    var outline: SheetOutline? { marker.flatMap(SheetOutline.read) }
    private var link: CADisplayLink?
    private var onFrame: ((CGFloat?) -> Void)?

    /// An animation of the sheet not begun yet begins once the update that added it (the one
    /// that reported the release) is committed, and is first drawn a frame later at the
    /// earliest (a frame at the most the screen shows a second, `FrameRate`); a frame read
    /// before then reads it one frame in, so what is committed with the release is not a
    /// frame behind the sheet's first one. (Over the reader, whose update at the release is
    /// long, the sheet's first frame was drawn some 25 ms in, 60 to 80 points along on a fast
    /// flick.)
    static var firstFrame: CFTimeInterval { FrameRate.frameDuration }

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
        link.preferredFrameRateRange = FrameRate.range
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
/// sets the sheet's own view back to opaque as a presentation with no animation ends. It is
/// hidden by an empty mask, not by its opacity: at opacity 0 the system skipped the sheet's
/// glass when the sheet changed height while hidden, and the sheet showed at its new height
/// with no glass, see-through until it moved again (iOS 27.2: every drag of the large sheet
/// over the tab view down to compact).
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
final class PlayerSheetReveal: NSObject, UIGestureRecognizerDelegate {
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
    /// A finger began moving the sheet (`frame`, from where it rested, `rest`; window
    /// points): returns whether the presenter's panel follows the finger from here
    /// (`followIntoPanel`), the system's own drag of the sheet then stopped. The owner's
    /// request: a drag of the open sheet plays the pull's way, under the finger, as a drag
    /// of the bar's capsule does.
    var onDragBegan: ((_ frame: CGRect, _ rest: CGRect) -> Bool)?
    /// The finger moved this far down (points) since the panel took the sheet's place.
    var onDragMoved: ((CGFloat) -> Void)?
    /// The finger let go at this speed (points a second, positive down), or the system cancelled the touch
    /// (true: not a choice to close).
    var onDragEnded: ((_ velocity: CGFloat, _ cancelled: Bool) -> Void)?
    /// Moves the sheet to a height while it is hidden (the player sets it).
    var setDetent: ((PlayerDetent) -> Void)?
    /// The system's dimming beside the presenter as it rests under each sheet, with the
    /// appearance it is drawn for (`restingDimming`).
    var onDimmingSeen: ((SheetDimming, SheetDimming.Appearance) -> Void)?
    /// The views hidden, with their masks, and whether their touches were stopped here (a
    /// hidden sheet takes none: an empty mask, unlike opacity 0, would leave it touchable).
    private var hidden: [HiddenView] = []
    /// The presenter, its tint undimmed while the sheet is hidden, and the tab view it
    /// hosts, kept dimmed meanwhile.
    private weak var undimmedPresenter: UIView?
    private var keptDimmed: [UIView] = []
    private weak var controller: UIViewController?
    /// The sheet hides in the panel's next update (`panelShown`).
    private var hidesWithPanel = false
    /// The sheet is closing into its source: it stays hidden until it is gone.
    private var isClosing = false
    private var watchesDismissal = false
    private let watchedGestures = NSHashTable<UIGestureRecognizer>.weakObjects()
    /// The app's own pan on the sheet, beside the system's (`sheetDragged`).
    private var drag: UIPanGestureRecognizer?
    /// Where the sheet rested as the drag began; nil once the drag is not the panel's.
    private var dragRest: CGRect?
    /// The finger's travel when the panel took the sheet's place, while it follows.
    private var dragStart: CGFloat?
    /// The finger's recent moves, for its speed at the lift: the pan's own velocity kept the
    /// last move's after the finger had stopped (a drag held still at compact and let go
    /// closed the player, seen).
    private var dragVelocity = PullVelocity()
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
        watchDrags(controller)
        Task { [weak self] in
            // The dimming as the system leaves it once the sheet is on screen.
            guard let self, await sheetSettled(), let seen = restingDimming else { return }
            onDimmingSeen?(seen.dimming, seen.appearance)
        }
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
        hidden = views.map { HiddenView(view: $0, mask: $0.layer.mask) }
        undimPresenter()
        #if DEBUG
        Self.logger.debug("Sheet hidden: \(views.map { String(describing: type(of: $0)) }.joined(separator: ", "), privacy: .public)")
        #endif
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for view in views { view.layer.mask = CALayer() }
        CATransaction.commit()
        // A finger on the sheet keeps its touch until it lifts (`sheetDragged`).
        if dragStart == nil { stopTouches() }
    }

    /// The hidden sheet and its dimming take no touches: they reach the panel's shield and the
    /// presenter under it. Only what this stops is given back (`restore`): a view the system
    /// had made untouchable stays the system's.
    private func stopTouches() {
        for index in hidden.indices where hidden[index].view?.isUserInteractionEnabled == true {
            hidden[index].view?.isUserInteractionEnabled = false
            hidden[index].stoppedTouches = true
        }
    }

    /// The system's dimming beside the presenter as it rests under the sheet, a modal sheet's
    /// (a nonmodal sheet's is clear), with the appearance it is drawn for; nil while anything
    /// moves it (a presentation, a dismissal, a fade), so no passing value is kept.
    private var restingDimming: (dimming: SheetDimming, appearance: SheetDimming.Appearance)? {
        guard let controller, controller.transitionCoordinator == nil, !controller.isBeingDismissed,
              let presenter = controller.presentingViewController?.view, let parent = presenter.superview
        else { return nil }
        for view in parent.subviews where view !== presenter && String(describing: type(of: view)).contains("Dimming") {
            guard view.layer.animationKeys()?.isEmpty ?? true,
                  let color = view.backgroundColor?.resolvedColor(with: view.traitCollection),
                  var dimming = SheetDimming(color)
            else { continue }
            dimming.opacity *= view.alpha
            let traits = view.traitCollection
            return (dimming, SheetDimming.Appearance(
                isDark: traits.userInterfaceStyle == .dark, isHighContrast: traits.accessibilityContrast == .high))
        }
        return nil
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
        for entry in hidden {
            entry.view?.layer.mask = entry.mask
            if entry.stoppedTouches { entry.view?.isUserInteractionEnabled = true }
        }
        CATransaction.commit()
        hidden = []
        redimPresenter()
    }

    /// The panel takes the app's tint, as the sheet does: over the tab view the system dims
    /// the tint of the presenter while the sheet is modal, the panel drawn in it included,
    /// and the panel's player drew its blues gray where the sheet's are blue (measured,
    /// iOS 27.2). Undimmed while the sheet is hidden; the tab view the presenter hosts, under
    /// the panel, stays dimmed, as under the sheet (its blue tab icon, blurred under the
    /// panel's glass, went gray as the sheet took the panel's place).
    private func undimPresenter() {
        guard let presenter = controller?.presentingViewController?.view, presenter.tintAdjustmentMode == .dimmed,
              presenter.superview?.tintAdjustmentMode != .dimmed
        else { return }
        keptDimmed = presenter.subviews.filter { String(describing: type(of: $0)).contains("TabView") }
        for view in keptDimmed { view.tintAdjustmentMode = .dimmed }
        presenter.tintAdjustmentMode = .normal
        undimmedPresenter = presenter
    }

    /// The presenter's tint as the system had it, the sheet showing again: dimmed while the
    /// sheet stays, as the system leaves it once the sheet is gone.
    private func redimPresenter(sheetStays: Bool? = nil) {
        guard let presenter = undimmedPresenter else { return }
        undimmedPresenter = nil
        let stays = sheetStays ?? controller.map { $0.presentingViewController != nil && !$0.isBeingDismissed } ?? false
        presenter.tintAdjustmentMode = stays ? .dimmed : .automatic
        for view in keptDimmed { view.tintAdjustmentMode = .automatic }
        keptDimmed = []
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

    /// A close's panel has landed in its source: the presenter's tint is the system's again
    /// (the sheet is gone or going). A swipe's dismissal is reported before the sheet hides
    /// (`sheetGone` then finds nothing to restore), so the close's own end restores it.
    func closeEnded() {
        redimPresenter(sheetStays: false)
    }

    /// The sheet's dismissal is over (as SwiftUI reports it: for a swipe, as the finger lets
    /// it go, before it has slid away): what was hidden shows again, unless the sheet closed
    /// into its source, whose views stay hidden while they leave (shown again as the next
    /// sheet comes).
    func sheetGone() {
        isPending = false
        watchesDismissal = false
        if isClosing {
            // The presenter's tint goes back to the system's (the tab view's stayed gray).
            redimPresenter(sheetStays: false)
        } else {
            restore()
        }
    }

    // MARK: Swipe down

    /// Follows the sheet's own pan gestures (the system's, on the sheet and the views it sits
    /// in), to learn when one starts the sheet's dismissal.
    private func watchSwipes(_ controller: UIViewController) {
        let container = controller.presentationController?.containerView
        var view = controller.presentationController?.presentedView
        while let current = view {
            for gesture in current.gestureRecognizers ?? [] where gesture is UIPanGestureRecognizer {
                guard gesture !== drag, !watchedGestures.contains(gesture) else { continue }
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

    // MARK: Drag

    /// Puts the app's own pan on the sheet: it sees every pan the system's see, and acts on
    /// none until the sheet moves.
    private func watchDrags(_ controller: UIViewController) {
        guard let view = controller.presentationController?.presentedView else { return }
        if let drag, drag.view === view { return }
        let drag = UIPanGestureRecognizer(target: self, action: #selector(sheetDragged))
        drag.cancelsTouchesInView = false
        drag.delaysTouchesEnded = false
        drag.delegate = self
        view.addGestureRecognizer(drag)
        self.drag = drag
    }

    /// The sheet's frame where the system has put it (not as drawn), in window points.
    private var sheetFrame: CGRect? {
        guard let view = controller?.presentationController?.presentedView, view.window != nil else { return nil }
        return view.convert(view.bounds, to: nil)
    }

    /// A pan on the sheet: once the system moves the sheet with it (a drag of the sheet, not
    /// of its content), the presenter's panel may take the sheet's place under the finger
    /// (`onDragBegan`); the system's pans are then stopped, and the panel follows this one.
    @objc private func sheetDragged(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            dragStart = nil
            dragRest = isClosing || !canCollapse ? nil : sheetFrame
        case .changed:
            if let dragStart {
                let y = gesture.translation(in: nil).y
                dragVelocity.add(y: y, at: CACurrentMediaTime())
                onDragMoved?(y - dragStart)
                return
            }
            guard let rest = dragRest, let frame = sheetFrame,
                  abs(frame.minY - rest.minY) > Self.dragSlop || abs(frame.height - rest.height) > Self.dragSlop
            else { return }
            guard !isClosing, canCollapse, onDragBegan?(frame, rest) == true else {
                // The large sheet stretched up is the system's (the presenters decline it); a
                // finger that turns back down past its height may still hand it over.
                if frame.minY >= rest.minY { dragRest = nil }
                return
            }
            #if DEBUG
            Self.logger.debug("Sheet drag taken: \(String(describing: frame), privacy: .public) from \(String(describing: rest), privacy: .public)")
            #endif
            dragStart = gesture.translation(in: nil).y
            dragVelocity = PullVelocity()
            dragVelocity.add(y: dragStart ?? 0, at: CACurrentMediaTime())
            stopSystemDrags()
        default:
            let wasFollowing = dragStart != nil
            dragStart = nil
            dragRest = nil
            guard wasFollowing else { return }
            let cancelled = gesture.state == .cancelled || gesture.state == .failed
            let velocity = cancelled
                ? 0 : dragVelocity.velocity(liftedAt: gesture.translation(in: nil).y, time: CACurrentMediaTime())
            onDragEnded?(velocity, cancelled)
            // The finger is off the hidden sheet: it takes no touches until it shows.
            stopTouches()
        }
    }

    /// The system lets go of the sheet (it goes back to its height, hidden): its pans on the
    /// sheet and the views around it, and any in the sheet that moves it (a scroll view at
    /// its top drags the sheet), are stopped.
    private func stopSystemDrags() {
        var pans = watchedGestures.allObjects
        var views = controller?.presentationController?.presentedView.map { [$0] } ?? []
        while let view = views.popLast() {
            pans += (view.gestureRecognizers ?? []).filter { $0 is UIPanGestureRecognizer }
            views += view.subviews
        }
        for pan in pans where pan !== drag && pan.isEnabled && (pan.state == .began || pan.state == .changed) {
            pan.isEnabled = false
            pan.isEnabled = true
        }
    }

    /// How far the sheet moves before the drag is the panel's.
    private static let dragSlop: CGFloat = 2

    /// A drag's panel took the sheet's place: the sheet goes hidden in the panel's update.
    func followIntoPanel() {
        hidesWithPanel = true
    }

    /// Runs `action` once no transition of the sheet runs: the dismissal the system began
    /// under a finger at compact, cancelled as the panel took over, animates back first, and
    /// a dismissal asked for meanwhile would be dropped.
    func afterTransition(_ action: @escaping @MainActor () -> Void) {
        guard let coordinator = controller?.transitionCoordinator else {
            action()
            return
        }
        let once = RunOnce(action)
        // A coordinator that can't queue the completion may run it all the same, or not: the
        // action then waits for the transition to end, and runs once either way.
        if !coordinator.animate(alongsideTransition: nil, completion: { _ in MainActor.assumeIsolated { once.run() } }) {
            Task {
                await transitionsEnded()
                once.run()
            }
        }
    }

    /// Waits (a second at most, at any frame rate) until no presentation or dismissal of the
    /// sheet runs.
    func transitionsEnded() async {
        let deadline = CACurrentMediaTime() + 1
        while CACurrentMediaTime() < deadline, controller?.transitionCoordinator != nil {
            await DisplayFrame.next()
        }
    }

    /// The sheet now, to tell it from a later one (`isPresenting`).
    var sheet: AnyObject? { controller }

    /// Whether `sheet` is still the sheet, presented and not on its way out.
    func isPresenting(_ sheet: AnyObject) -> Bool {
        guard let controller, controller === sheet else { return false }
        return controller.presentingViewController != nil && !controller.isBeingDismissed
    }

    /// Dismisses the sheet with no animation, past SwiftUI (whose presentation is off already).
    func dismissSheet() {
        controller?.presentingViewController?.dismiss(animated: false)
    }

    /// Waits (a second at most, at any frame rate) until the system is done with the sheet:
    /// no presentation or dismissal of it running (a pull's presentation with no animation, a
    /// dismissal begun under a finger and cancelled as the panel took over), and it drawn
    /// where the system has put it, back at a height after a drag let it go. A hidden sheet
    /// shows only then: shown mid-way, its glass once stayed unseen until it moved again.
    /// Whether it settled (not gone, not still moving at the deadline).
    @discardableResult
    func sheetSettled() async -> Bool {
        let deadline = CACurrentMediaTime() + 1
        while CACurrentMediaTime() < deadline {
            guard let controller, let model = sheetFrame, let drawn = drawnSheetFrame else { return false }
            if controller.transitionCoordinator == nil,
               abs(model.minY - drawn.minY) < 0.5, abs(model.height - drawn.height) < 0.5 {
                return true
            }
            await DisplayFrame.next()
        }
        return false
    }

    /// The sheet's frame as drawn now, in window points.
    private var drawnSheetFrame: CGRect? {
        guard let view = controller?.presentationController?.presentedView, let window = view.window,
              let layer = view.layer.presentation(), let windowLayer = window.layer.presentation()
        else { return nil }
        return layer.convert(layer.bounds, to: windowLayer)
    }
}

extension PlayerSheetReveal {
    /// The app's pan goes along with every other on the sheet.
    nonisolated func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

/// A view the sheet's hiding covered, and what it had (held weakly: a dismissed sheet's views
/// go with it).
private struct HiddenView {
    weak var view: UIView?
    var mask: CALayer?
    var stoppedTouches = false
}

/// An action run at most once, whichever of its callers comes first.
@MainActor
private final class RunOnce {
    private var action: (@MainActor () -> Void)?

    init(_ action: @escaping @MainActor () -> Void) {
        self.action = action
    }

    func run() {
        let action = action
        self.action = nil
        action?()
    }
}
