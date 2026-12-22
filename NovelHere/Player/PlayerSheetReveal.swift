import SwiftUI
import UIKit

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
/// Nor is it modal while it is hidden (`liftPresenter`): under a modal sheet the system
/// flattens the presenter's glass, the panel's and its buttons' with it, so the panel lost its
/// shadow and its buttons went gray for the frames before the sheet showed (the owner, seen).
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
    /// The finger let go at this speed (points a second, positive down), or the system canceled the touch
    /// (true: not a choice to close).
    var onDragEnded: ((_ velocity: CGFloat, _ canceled: Bool) -> Void)?
    /// A picture of the sheet is sliding off the screen, the sheet hidden (`slideAway`): the
    /// presenter turns its presentation off with no animation.
    var onSlidingAway: (() -> Void)?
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
    private weak var tintPresenter: UIView?
    /// The hidden sheet, modal once it shows (`liftPresenter`).
    private weak var loweredSheet: UISheetPresentationController?
    private var keptDimmed: [UIView] = []
    private weak var controller: UIViewController?
    /// A view inside the sheet, under every view the system rounds (`PlayerSheetMarker`).
    private weak var marker: UIView?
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

    /// The sheet came on screen (`PlayerSheetMarker`).
    func sheetAdded(_ controller: UIViewController, marker: UIView? = nil) {
        // A sheet that closed into its source left hidden: those views are gone.
        isClosing = false
        hidesWithPanel = false
        restore()
        self.controller = controller
        self.marker = marker
        watchSwipes(controller)
        watchDrags(controller)
        Task { [weak self] in
            guard let self, await sheetSettled() else { return }
            // Hidden under the panel, the hand-off learns it (`PlayerSheetHandOff.sheetShown`).
            guard hidden.isEmpty else { return }
            if let bar { PlayerSheetBar.shared.learn(bar.place, screenHeight: bar.screenHeight) }
            reportDimming()
        }
        guard isPending else { return }
        isPending = false
        hide()
    }

    /// The sheet's navigation bar as it stands, and its screen's height, for the panel's copy
    /// of the player to meet it (`PlayerSheetBar`).
    var bar: (place: PlayerSheetBar.Place, screenHeight: CGFloat)? {
        guard let controller, let height = controller.viewIfLoaded?.window?.bounds.height,
              let place = PlayerSheetBar.Place(sheet: controller) else { return nil }
        return (place, height)
    }

    /// The sheet's glass as UIKit draws it now, hidden or not (`SheetOutline`).
    var outline: SheetOutline? { marker.flatMap(SheetOutline.read) }

    /// The size of the window the sheet is in; nil with none.
    var windowSize: CGSize? { controller?.viewIfLoaded?.window?.bounds.size }

    /// Whether the sheet is where it rests, hidden or not, so its shape is one to learn: no
    /// transition of it running, no finger moving it, drawn where the system has put it, and
    /// nothing presented over it (under another sheet it is pushed back, drawn smaller).
    var isAtRest: Bool {
        guard let controller, controller.transitionCoordinator == nil, !controller.isBeingDismissed,
              controller.presentedViewController == nil, drag?.state != .began, drag?.state != .changed,
              let model = sheetFrame, let drawn = drawnSheetFrame
        else { return false }
        return abs(model.minY - drawn.minY) < 0.5 && abs(model.height - drawn.height) < 0.5
            && abs(model.width - drawn.width) < 0.5
    }

    /// The dimming as the system leaves it once the sheet is on screen.
    private func reportDimming() {
        guard let seen = restingDimming else { return }
        onDimmingSeen?(seen.dimming, seen.appearance)
    }

    private func hide() {
        guard hidden.isEmpty, let controller, let container = controller.presentationController?.containerView else {
            return
        }
        let views = [container] + dimmingViews(of: controller)
        hidden = views.map { HiddenView(view: $0, mask: $0.layer.mask) }
        undimPresenter()
        liftPresenter()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for view in views { view.layer.mask = CALayer() }
        CATransaction.commit()
        // A finger on the sheet keeps its touch until it lifts (`sheetDragged`).
        if dragStart == nil { stopTouches() }
    }

    /// The system's dimming under `controller`'s sheet, beside its presenter.
    private func dimmingViews(of controller: UIViewController) -> [UIView] {
        guard let presenter = controller.presentingViewController?.view, let parent = presenter.superview else { return [] }
        return parent.subviews.filter {
            $0 !== presenter && String(describing: type(of: $0)).contains("Dimming")
        }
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
        lowerPresenter()
        redimPresenter()
        Task { [weak self] in
            // The dimming of a sheet presented hidden, now that it is the system's again.
            guard let self, await sheetSettled(), hidden.isEmpty else { return }
            reportDimming()
        }
    }

    /// The presenter's glass is drawn as with no sheet over it while the sheet is hidden: under
    /// a modal sheet the system flattens all of it, the panel's too (no shadow, no highlights,
    /// its buttons gray), and a nonmodal one leaves it. A sheet nonmodal at some height already
    /// (over the reader) stays as it is. Nothing to do before iOS 26: no glass, and the player's
    /// tallest height is not the system's large on an iPhone (`PlayerDetent.largeHeight`).
    private func liftPresenter() {
        guard #available(iOS 26, *),
              let sheet = controller?.presentationController as? UISheetPresentationController,
              sheet.largestUndimmedDetentIdentifier == nil
        else { return }
        sheet.largestUndimmedDetentIdentifier = .large
        loweredSheet = sheet
    }

    /// The sheet shows, modal again.
    private func lowerPresenter() {
        loweredSheet?.largestUndimmedDetentIdentifier = nil
        loweredSheet = nil
    }

    /// The panel takes the app's tint, as the sheet does: over the tab view the system dims
    /// the tint of the presenter while the sheet is modal, the panel drawn in it included,
    /// and the panel's player drew its blues gray where the sheet's are blue (measured,
    /// iOS 27.2). Undimmed while the sheet is hidden; the tab view the presenter hosts, under
    /// the panel, stays dimmed, as under the sheet (its blue tab icon, blurred under the
    /// panel's glass, went gray as the sheet took the panel's place). An explicit tint on the
    /// panel's player does not keep its blues (they went gray for the two frames the sheet
    /// was presented hidden, measured, iOS 27.2): the presenter's own mode has to change.
    private func undimPresenter() {
        guard let presenter = controller?.presentingViewController?.view, presenter.tintAdjustmentMode == .dimmed,
              presenter.superview?.tintAdjustmentMode != .dimmed
        else { return }
        keptDimmed = presenter.subviews.filter { String(describing: type(of: $0)).contains("TabView") }
        for view in keptDimmed { view.tintAdjustmentMode = .dimmed }
        presenter.tintAdjustmentMode = .normal
        tintPresenter = presenter
    }

    /// The presenter's tint as the system had it, the sheet showing again: dimmed while the
    /// sheet stays, as the system leaves it once the sheet is gone.
    private func redimPresenter(sheetStays: Bool? = nil) {
        let stays = sheetStays ?? controller.map { $0.presentingViewController != nil && !$0.isBeingDismissed } ?? false
        tintPresenter?.tintAdjustmentMode = stays ? .dimmed : .automatic
        if !stays { tintPresenter = nil }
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
        // Opening the reader bypasses closeEnded(). Release any explicit dimming
        // from the sheet hand-off even when the masks were already restored.
        redimPresenter(sheetStays: false)
        if !isClosing { restore() }
    }

    // MARK: Open in Reader

    /// The sheet leaves for the reader: a picture of it slides off the screen, then a page in
    /// the reader's color rises (`ReaderRise`), over the sheet itself, hidden and dismissed with no
    /// animation (`onSlidingAway`). Nil, with nothing done, while a transition of the sheet
    /// runs or it is hidden: the system then dismisses it its own way.
    ///
    /// - Parameters:
    ///   - glass: the sheet's outline where its glass shows (below the large height): a picture
    ///     of the sheet alone has none, so the window is pictured there instead.
    ///   - page: the reader's page color.
    func slideAway(glass: SheetOutline?, page: UIColor) -> ReaderRise? {
        guard hidden.isEmpty, let onSlidingAway, let controller, controller.transitionCoordinator == nil,
              let sheet = controller.presentationController?.presentedView, let window = sheet.window,
              let frame = glass?.frame ?? drawnSheetFrame,
              let picture = glass == nil
                  ? sheet.snapshotView(afterScreenUpdates: false)
                  : window.resizableSnapshotView(from: frame, afterScreenUpdates: false, withCapInsets: .zero)
        else { return nil }
        if let glass { picture.layer.mask = glass.mask }
        picture.frame = frame
        let shade = restingDimming.map { UIColor($0.dimming.color).withAlphaComponent($0.dimming.opacity) }
        let rise = ReaderRise()
        rise.begin(in: window, picture: picture, shade: shade, page: page)
        isClosing = true
        hide()
        Task {
            // The slide is on its way before the dismissal takes the main thread.
            await DisplayFrame.next()
            onSlidingAway()
        }
        return rise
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
            dragStart = gesture.translation(in: nil).y
            dragVelocity = PullVelocity()
            dragVelocity.add(y: dragStart ?? 0, at: CACurrentMediaTime())
            stopSystemDrags()
        default:
            let wasFollowing = dragStart != nil
            dragStart = nil
            dragRest = nil
            guard wasFollowing else { return }
            let canceled = gesture.state == .cancelled || gesture.state == .failed
            let velocity = canceled
                ? 0 : dragVelocity.velocity(liftedAt: gesture.translation(in: nil).y, time: CACurrentMediaTime())
            onDragEnded?(velocity, canceled)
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
    /// under a finger at compact, canceled as the panel took over, animates back first, and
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

    /// How long a wait on the system's sheet lasts at most (`transitionsEnded`,
    /// `sheetSettled`): longer than any move the system makes of it (its spring between the
    /// heights settles within about half a second, `PlayerSheetMotion`; a presentation with no
    /// animation takes a frame or two, an animated dismissal well under a second), so only a
    /// sheet moved again on the way, or a transition that never ends, reaches it.
    nonisolated static let settleLimit: CFTimeInterval = 1

    /// Waits (`settleLimit` at most, at any frame rate) until no presentation or dismissal of
    /// the sheet runs.
    func transitionsEnded() async {
        let deadline = CACurrentMediaTime() + Self.settleLimit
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

    /// Waits (`settleLimit` at most, at any frame rate) until the system is done with the
    /// sheet: no presentation or dismissal of it running (a pull's presentation with no
    /// animation, a dismissal begun under a finger and canceled as the panel took over), and
    /// it drawn where the system has put it, back at a height after a drag let it go. A hidden
    /// sheet shows then, not mid-way (its glass once stayed unseen until it moved again).
    /// Whether it settled: false at once for a sheet gone (out of the window, or none), and
    /// for one still moving or being dismissed at the limit; a frame that comes past the limit
    /// (the app held up, or away) is looked at all the same. What a false means is the
    /// caller's (`PlayerSheetHandOff.takesPanelsPlace`).
    func sheetSettled() async -> Bool {
        let deadline = CACurrentMediaTime() + Self.settleLimit
        while true {
            guard let controller, let model = sheetFrame, let drawn = drawnSheetFrame else { return false }
            if controller.transitionCoordinator == nil,
               abs(model.minY - drawn.minY) < 0.5, abs(model.height - drawn.height) < 0.5 {
                return true
            }
            guard CACurrentMediaTime() < deadline else { return false }
            await DisplayFrame.next()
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
