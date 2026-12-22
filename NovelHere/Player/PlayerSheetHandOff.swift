import SwiftUI

/// One presenter's hand-offs between the pull's panel and the player sheet (decision 82): the
/// reader's, out of the bar's capsule, and the root's, out of the mini player, run the same
/// steps, written here once. The panel goes up out of the source and the sheet, presented
/// hidden where the panel came to rest, takes its place (`expand`, `begin` and `release`,
/// `sheetShown`); the sheet closing goes hidden as the panel takes its place and shrinks back
/// into the source (`close`); a drag of the open sheet hands it to the panel under the finger
/// and back (`dragBegan`, `dragEnded`). The player asked for while a pull shows (the
/// source's tap, the Listen tab's card) is answered here too (`playerAsked`), so it never
/// slides a second sheet over the panel. What differs between the presenters (whether the
/// sheet may come, how it is presented, what follows it) is the `host`'s.
///
/// Every continuation acts only on the pull it began with (`PlayerPull.token`), and every
/// hand-off ends: one the system never finished is recovered (`recover`), and a close always
/// leaves the sheet gone (`finishClose`), never on screen unseen.
@MainActor
final class PlayerSheetHandOff {
    let pull: PlayerPull
    let reveal = PlayerSheetReveal()
    /// What the presenter does at each step, set as its state changes.
    var host = Host()

    /// The presenter's side of the hand-offs.
    struct Host {
        /// Whether the sheet may come now (one sheet at a time; the book is still there).
        var canPresent: @MainActor () -> Bool = { false }
        /// Presents the sheet at `detent` with no animation (it comes hidden under the panel),
        /// what follows it in the presenter animating as it would.
        var present: @MainActor (PlayerDetent) -> Void = { _ in }
        /// Presents the sheet at `detent` the system's way, sliding up: the panel gave up
        /// waiting for the book to open for listening and went back into the source, and the
        /// book is open now, nothing asked of the source since (a presenter whose source a
        /// finger holds presents nothing).
        var presentSliding: @MainActor (PlayerDetent) -> Void = { _ in }
        /// Whether the sheet's presentation is on (its binding).
        var isPresented: @MainActor () -> Bool = { false }
        /// Turns the sheet's presentation off.
        var dismiss: @MainActor () -> Void = {}
        /// The panel took the sheet's place (a close, a drag): the presenter stops following
        /// the sheet.
        var covered: @MainActor () -> Void = {}
        /// The sheet is the presenter's again, at `detent`, after the panel held its place (a
        /// drag let go at a height, a hand-off recovered). A presenter that follows the sheet's
        /// reports hands the panel over from its report (`sheetShown`), a frame on.
        var uncovered: @MainActor (PlayerDetent) -> Void = { _ in }
        /// The pull is over (in the update that removes the panel).
        var ended: @MainActor () -> Void = {}
    }

    /// The sheet's frame as it last reported it (window points), and its height.
    private(set) var lastFrame: CGRect?
    var lastDetent: PlayerDetent?
    /// The panel holds the presented sheet's place under a finger, from the drag's takeover
    /// until the sheet is the presenter's again or goes.
    private(set) var followsDrag = false
    /// The panel's top as it took the sheet's place under a finger.
    private var dragStart: CGFloat = 0
    /// What the sheet waits for before it may come (the book opening for listening, begun
    /// with a finger's pull).
    private var opening: Task<Void, Never>?
    /// The panel's last frames before the sheet shows in its place (`sheetShown`).
    private var ending: Task<Void, Never>?
    /// The sheet a close is taking away (`finishClose`).
    private weak var closingSheet: AnyObject?
    /// How many times the source was asked for something (a tap's expansion, a pull, a close,
    /// a drag of the sheet): a sheet waited for past the panel's way back answers only the
    /// last.
    private var requests = 0
    /// The sheet a pull let go at a height asked for, its book open while the panel was still
    /// going back into the source (it gave up waiting): it slides up once the panel is there.
    private var lateSheet: (detent: PlayerDetent, request: Int)?
    /// The player asked for while a close's panel was going back into the source
    /// (`playerAsked`), and the request it was: the close that lands takes it (`finishClose`).
    private var askedDuringClose: (open: @MainActor () -> Void, request: Int)?

    init(pull: PlayerPull = PlayerPull()) {
        self.pull = pull
        reveal.onDragMoved = { [weak self] dy in self?.dragMoved(dy) }
        reveal.onDragEnded = { [weak self] velocity, canceled in self?.dragEnded(velocity: velocity, canceled: canceled) }
        reveal.onSlidingAway = { [weak self] in
            withoutAnimation { self?.host.dismiss() }
        }
    }

    // MARK: The player asked for

    /// The player was asked for (the source's tap, the Listen tab's card): `open` is what the
    /// presenter does with no pull showing. With no pull it runs now. While a close's panel
    /// goes back into the source it runs once the panel is there and the sheet that closed is
    /// gone, as the system presents a sheet asked for during a dismissal once that has
    /// finished; a later request replaces it. While the player is coming (the panel going up,
    /// waiting at a height for its sheet, under a finger) it asks for nothing more, as a sheet
    /// already presented takes none. (Touches stop at the panel, and the reader's capsule is
    /// transparent while a pull shows: an assistive technology's activation, such as
    /// VoiceOver's double tap, is what reaches the mini player or the card then.)
    func playerAsked(_ open: @escaping @MainActor () -> Void) {
        guard pull.isActive else {
            open()
            return
        }
        guard pull.settling == .dismiss else { return }
        asked()
        askedDuringClose = (open, requests)
    }

    // MARK: Out of the source

    /// A tap's expansion out of the source to `target` (the headphones, the mini player): the
    /// panel is drawn on the source first, then goes up, where the sheet takes its place. (A
    /// tap that opens the book for listening does so first, the source itself and touchable
    /// meanwhile, not under the panel.)
    func expand(_ geometry: PlayerPullGeometry, to target: PlayerPull.Target) {
        asked()
        pull.expand(geometry, to: target)
        opening = nil
        let token = pull.token
        Task {
            await DisplayFrame.next()
            guard pull.isCurrent(token) else { return }
            settle(target, top: geometry.top(for: target), animation: PlayerPullLook.expand)
        }
    }

    /// A finger began pulling the panel out of the source.
    func begin(_ geometry: PlayerPullGeometry, top: CGFloat, opening: Task<Void, Never>? = nil) {
        asked()
        pull.begin(geometry, top: top)
        self.opening = opening
    }

    /// The finger let the pull go: the panel settles back into the source or at a height.
    func release(velocity: CGFloat) {
        guard let (target, top) = pull.release(velocity: velocity) else { return }
        settle(target, top: top)
    }

    /// The panel goes to `top`; once there, the sheet takes its place at a height, or the
    /// pull ends in the source. A finger that let go where the panel is moves nothing.
    private func settle(_ target: PlayerPull.Target, top: CGFloat, animation: Animation = PlayerPullLook.settle) {
        let token = pull.token
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            pull.top = top
            pull.drop = 0
        } completion: { [self] in
            guard pull.isCurrent(token) else { return }
            if target == .dismiss {
                closeLanded()
            } else {
                presentAtRest(target, token: token)
            }
        }
    }

    /// The panel is at rest at a height: the sheet is presented there, hidden, once the book
    /// a finger's pull opened for listening is open; the panel goes once the sheet is on
    /// screen (`sheetShown`). The book is waited for a hand-off's time at most
    /// (`PlayerPull.limitHandOff`), the panel taking touches meanwhile: past it the panel goes
    /// back into the source, and the sheet slides up the system's way once the book is open
    /// and the panel is back, unless the source was asked for something since.
    private func presentAtRest(_ target: PlayerPull.Target, token: Int) {
        let detent: PlayerDetent = target == .large ? .large : .compact
        guard let opening else {
            present(detent, token: token)
            return
        }
        let limit = pull.limitHandOff { [weak self] in self?.recover() }
        let request = requests
        Task {
            await opening.value
            limit.cancel()
            if pull.isCurrent(token) {
                present(detent, token: token)
            } else if requests == request {
                lateSheet = (detent, request)
                // Still going back into the source: the sheet comes as the panel lands.
                if !pull.isActive { presentLateSheet() }
            }
        }
    }

    /// The source was asked for something: a sheet waited for until now no longer answers it.
    private func asked() {
        requests += 1
        lateSheet = nil
        askedDuringClose = nil
    }

    /// The sheet a pull past its wait asked for slides up, the panel back in the source and
    /// nothing asked of it since.
    private func presentLateSheet() {
        guard let late = lateSheet else { return }
        lateSheet = nil
        guard late.request == requests, !pull.isActive, host.canPresent() else { return }
        host.presentSliding(late.detent)
    }

    private func present(_ detent: PlayerDetent, token: Int) {
        guard pull.isCurrent(token) else { return }
        // Another sheet came up meanwhile, or the book went: no sheet can come.
        guard host.canPresent() else {
            abandon()
            return
        }
        reveal.isPending = true
        host.present(detent)
        pull.limitHandOff { [weak self] in self?.recover() }
    }

    /// The sheet reported its frame (window points; nil once it has gone).
    func sheetFrame(_ frame: CGRect?) {
        lastFrame = frame
    }

    /// The sheet reported itself on screen where the panel is: a frame on, once the system is
    /// done with it (its glass shown mid-way could stay unseen until it moved again), the
    /// panel goes and the sheet shows in the same update (`PlayerPullPanel`'s cue; a frame on
    /// all the same with no panel to update), unless the presenter turned it off meanwhile and
    /// it went or is going (`takesPanelsPlace`). With no pull, a hidden sheet just shows.
    func sheetShown() {
        // Closing: the sheet stays hidden until it is gone.
        guard pull.settling != .dismiss else { return }
        guard pull.settling != nil else {
            reveal.show()
            return
        }
        guard ending == nil else { return }
        let token = pull.token
        ending = Task {
            await DisplayFrame.next()
            let settled = await reveal.sheetSettled()
            // Canceled by `recover` or `abandon`, which have let this task go.
            guard !Task.isCancelled else { return }
            if settled, pull.isCurrent(token) { await meetSheet() }
            guard !Task.isCancelled else { return }
            if pull.isCurrent(token), takesPanelsPlace(settled: settled) {
                end()
                await DisplayFrame.next()
                reveal.show()
            }
            ending = nil
        }
    }

    /// The panel goes to the sheet hidden under it at rest, before the sheet takes its place:
    /// its shape to the sheet's (`sheetsShape`) and its copy of the player to where the sheet
    /// has its bar (`PlayerSheetBar`), in one move. None, and no wait, once a sheet has been
    /// seen on this screen, or where the first guesses met it.
    private func meetSheet() async {
        let bar = PlayerSheetBar.shared, isCard = pull.geometry?.sheet.isCard ?? false
        let sheets = reveal.bar
        let shape = sheetsShape()
        let barMoves = sheets.map {
            bar.shift(screenHeight: $0.screenHeight, isCard: isCard) != bar.shift(to: $0.place)
        } ?? false
        func learnBar() {
            if let sheets { bar.learn(sheets.place, screenHeight: sheets.screenHeight) }
        }
        guard barMoves || shape != nil else {
            learnBar()
            return
        }
        if let shape { learn(shape) }
        await withCheckedContinuation { continuation in
            withAnimation(PlayerPullLook.settle, completionCriteria: .logicallyComplete) {
                learnBar()
                if let shape { pull.meet(shape) }
            } completion: {
                continuation.resume()
            }
        }
    }

    /// The pull's shapes with the real sheet's, where the panel at rest is drawn otherwise than
    /// the sheet under it (`PlayerPullGeometry.meeting`).
    private func sheetsShape() -> PlayerPullGeometry? {
        guard let geometry = pull.geometry, let target = pull.settling, reveal.isAtRest,
              let frame = lastFrame, let outline = reveal.outline
        else { return nil }
        return geometry.meeting(frame: frame, outline: outline, at: target)
    }

    /// The sheet met is the one the dimming under it and the next pull go by from here (kept
    /// across launches once it has rested on screen, `FullPlayerView`).
    private func learn(_ shape: PlayerPullGeometry) {
        let height = shape.screen.height
        if pull.settling == .compact || shape.sheet.isCard { FloatingSheet.learned[height] = shape.sheet }
        if pull.settling == .large, let radius = shape.largeCornerRadius {
            FloatingSheet.learnedLargeCornerRadius[height] = radius
        }
    }

    // MARK: Back into the source

    /// The player closes into the source (its close button; a swipe down that let it go,
    /// drawn at `swiped`): the panel shows where the sheet is drawn (`sheetTop`), the sheet
    /// goes hidden in the same update and is dismissed unseen (a swipe's dismissal goes on as
    /// the system runs it), and the panel shrinks into the source. False where it can't start
    /// (no place for the panel): the sheet then slides away as the system dismisses it.
    func close(_ geometry: PlayerPullGeometry, swiped: CGRect?, sheetTop: CGFloat?) -> Bool {
        guard let start = swiped.map(geometry.swipeStart) ?? sheetTop.map({ (top: $0, drop: CGFloat(0)) }) else {
            return false
        }
        asked()
        let isSwipe = swiped != nil
        pull.collapse(geometry, from: start.top, drop: start.drop)
        pull.limitHandOff { [weak self] in self?.recover() }
        closingSheet = reveal.sheet
        reveal.closeIntoPanel()
        host.covered()
        let token = pull.token
        Task {
            // The panel has been drawn where the sheet was, where its way starts.
            await DisplayFrame.next()
            guard pull.isCurrent(token) else { return }
            if !isSwipe { dismissAfterTransition() }
            // A swipe's speed carries on as a release's does; a tap's way starts at rest.
            settle(.dismiss, top: geometry.top(for: .dismiss), animation: isSwipe ? PlayerPullLook.settle : PlayerPullLook.expand)
        }
        return true
    }

    /// The sheet is dismissed once no transition of it runs: the dismissal the system began
    /// under a finger at compact, canceled as the panel took over, animates back first.
    private func dismissAfterTransition() {
        reveal.afterTransition { [weak self] in
            guard let self else { return }
            withoutAnimation { host.dismiss() }
        }
    }

    /// A close's panel is back in the source: the pull ends, and the sheet is made sure gone
    /// (or, for a pull that gave up waiting for its book, the sheet it asked for comes); the
    /// player asked for during the close comes once the sheet is gone (`finishClose`).
    private func closeLanded() {
        end()
        reveal.closeEnded()
        finishClose()
        presentLateSheet()
    }

    /// A close leaves no sheet behind: once no transition of it runs and SwiftUI has updated
    /// (a dismissal it has queued goes as its own), the sheet that closed, if still presented
    /// (its dismissal never asked for, or dropped), is dismissed with no animation, unseen as
    /// it has been since the close began. Left presented it would stay hidden, with the
    /// player's own controls unreachable until the presenter went. A sheet opened since, and
    /// a new pull's, are left alone. The player asked for during the close is then asked for
    /// (`playerAsked`), unless anything was asked of the source since, a pull shows, or no
    /// sheet may come.
    private func finishClose() {
        let sheet = closingSheet
        closingSheet = nil
        // This close's own: a close still finishing never acts on a later one's.
        let waiting = askedDuringClose
        askedDuringClose = nil
        Task { [weak sheet] in
            await reveal.transitionsEnded()
            await DisplayFrame.next()
            // A pull since: the source was asked for again (`asked`), and the sheet is its.
            guard !pull.isActive else { return }
            if let sheet, reveal.isPresenting(sheet) {
                if host.isPresented() {
                    withoutAnimation { host.dismiss() }
                } else {
                    reveal.dismissSheet()
                }
                // The player asked for comes in a later update than this dismissal.
                await DisplayFrame.next()
            }
            guard let waiting, waiting.request == requests, !pull.isActive, host.canPresent() else { return }
            waiting.open()
        }
    }

    // MARK: A drag of the open sheet

    /// A finger moving the open sheet (drawn at `frame`) is the panel's from here: it takes the
    /// sheet's place under the finger, the sheet going hidden in its update.
    func dragBegan(_ geometry: PlayerPullGeometry, frame: CGRect) {
        asked()
        pull.begin(geometry, top: frame.minY)
        dragStart = pull.top ?? frame.minY
        followsDrag = true
        reveal.followIntoPanel()
        host.covered()
    }

    private func dragMoved(_ dy: CGFloat) {
        pull.move(to: dragStart + dy)
    }

    /// The finger let the sheet's panel go (`canceled`: the system took the touch, not a
    /// choice to close): back into the source, the sheet dismissed unseen, as a close; or to
    /// a height, where the hidden sheet goes too and shows once the panel and it are there.
    private func dragEnded(velocity: CGFloat, canceled: Bool) {
        guard let (target, top) = pull.release(velocity: velocity, closes: !canceled) else { return }
        pull.limitHandOff { [weak self] in self?.recover() }
        guard target != .dismiss else {
            followsDrag = false
            closingSheet = reveal.sheet
            reveal.closeIntoPanel()
            dismissAfterTransition()
            settle(.dismiss, top: top)
            return
        }
        let detent: PlayerDetent = target == .large ? .large : .compact
        reveal.setDetent?(detent)
        let token = pull.token
        withAnimation(PlayerPullLook.settle, completionCriteria: .logicallyComplete) {
            pull.top = top
        } completion: { [self] in
            guard pull.isCurrent(token) else { return }
            Task {
                // Settled or not, the sheet is the presenter's again while its presentation is
                // on: one still moving at the wait's limit is handed back as it is (over the
                // reader, its report waits on it once more), and one gone past SwiftUI is never
                // reported (`takesPanelsPlace`). One SwiftUI dismissed meanwhile is left to its
                // report (`sheetGone`), which sends the panel back into the source.
                let settled = await reveal.sheetSettled()
                guard pull.isCurrent(token), host.isPresented() else { return }
                // The first time at this height, the panel meets the sheet there too.
                if settled { await meetSheet() }
                guard pull.isCurrent(token), host.isPresented() else { return }
                followsDrag = false
                host.uncovered(detent)
                // With no report to wait for, the panel goes now, the sheet shown in its update;
                // and shown here a frame on as `sheetShown` does, for a panel that left the
                // tree meanwhile (a rotation, playback ended), whose update never comes.
                guard ending == nil else { return }
                end()
                let ended = pull.token
                await DisplayFrame.next()
                // Unless a new pull took the sheet under a finger in that frame.
                if pull.isCurrent(ended) { reveal.show() }
            }
        }
    }

    /// Whether the sheet a hand-off waited on (`PlayerSheetReveal.sheetSettled`) takes the
    /// panel's place now: it came to rest, or it is still the presenter's. One still presented
    /// but moving at the wait's limit (a height changed again on the way, its rest not the
    /// panel's anyway) shows as it moves, its glass kept by the mask; one gone past SwiftUI,
    /// its presentation still on, is never reported, so it is handed over now rather than at
    /// the hand-off's limit for the same end (`recover`). Only one the presenter turned off
    /// (the playback error's alert, a route elsewhere) that UIKit has taken or is taking away
    /// is left to its dismissal's report (`sheetGone`), which sends the panel back into the
    /// source rather than end it in a frame; one whose dismissal UIKit dropped, still
    /// presented, shows (hidden, its controls would be out of reach: `finishClose`).
    private func takesPanelsPlace(settled: Bool) -> Bool {
        settled || host.isPresented() || reveal.sheet.map { reveal.isPresenting($0) } ?? false
    }

    // MARK: Ends

    /// A hand-off that can't go on (no sheet may come, or the sheet went, or it never came):
    /// the panel goes back into the source, as a close's does, not gone in a frame. With the
    /// player's sheet itself up or coming, the panel goes at once (it would shrink under the
    /// sheet as it slid up).
    private func abandon() {
        ending?.cancel()
        ending = nil
        guard let geometry = pull.meeting ?? pull.geometry, let top = pull.top, !host.isPresented() else {
            end()
            return
        }
        followsDrag = false
        pull.collapse(geometry, from: top)
        pull.limitHandOff { [weak self] in self?.recover() }
        settle(.dismiss, top: geometry.top(for: .dismiss), animation: PlayerPullLook.expand)
    }

    /// The pull is over: the panel goes in an update with no animation.
    private func end() {
        withoutAnimation {
            pull.end()
            host.ended()
        }
        followsDrag = false
        opening = nil
    }

    /// A hand-off that never finished (`PlayerPull.limitHandOff`): a sheet still presented is
    /// the presenter's again, shown where it is, the panel gone; with none (it never came; one
    /// that does won't come hidden), the panel goes back into the source; closing, the panel
    /// goes and the sheet is made sure gone.
    func recover() {
        ending?.cancel()
        ending = nil
        reveal.isPending = false
        if pull.settling == .dismiss {
            closeLanded()
            return
        }
        guard host.isPresented() else {
            abandon()
            return
        }
        end()
        reveal.show()
        host.uncovered(lastDetent ?? .compact)
    }

    /// The sheet's dismissal has finished (as SwiftUI reports it: for a swipe, as the finger
    /// lets it go). A pull waiting to hand over to it (a drag's let go at a height, one
    /// presented hidden) has no sheet now: its panel goes back into the source; under a
    /// finger still, it goes. A close's goes on into the source.
    func sheetGone() {
        lastFrame = nil
        let wasFollowing = followsDrag
        followsDrag = false
        reveal.sheetGone()
        guard pull.isActive, pull.settling != .dismiss, wasFollowing || pull.settling != nil else { return }
        if pull.isDragging {
            ending?.cancel()
            ending = nil
            end()
        } else {
            abandon()
        }
    }
}
