import CoreGraphics
import Testing
import UIKit
@testable import NovelHere

/// The hand-offs between the pull's panel and the player sheet (decision 82): every one ends,
/// and one that can't go on sends the panel back into its source rather than drop it.
@MainActor
struct PlayerSheetHandOffTests {
    /// The iPhone 18 Pro's shapes (as in `PlayerPullTests`).
    private let geometry = PlayerPullGeometry(
        capsule: CGRect(x: 148, y: 800, width: 106, height: 48), screen: CGSize(width: 402, height: 874),
        compactHeight: 224, largeHeight: 778,
        sheet: FloatingSheet(
            scale: 0.96, bottom: 833.4, glassBottom: 866.7, cornerRadius: 38 * 0.96, bottomCornerRadius: 54 * 0.96),
        bottomInset: 34)

    /// What the presenter was told.
    private final class Presenter {
        var isPresented = false
        var uncovered: [PlayerDetent] = []
        var slid: [PlayerDetent] = []
        var ended = 0
        /// Another sheet is up, or the book has gone: no sheet may come.
        var blocksSheet = false
    }

    /// What the player's requests did.
    private final class Opened {
        var log: [String] = []
    }

    private func handOff(_ presenter: Presenter) -> PlayerSheetHandOff {
        let handOff = PlayerSheetHandOff()
        handOff.host = PlayerSheetHandOff.Host(
            canPresent: { !presenter.isPresented && !presenter.blocksSheet },
            presentSliding: { presenter.slid.append($0) },
            isPresented: { presenter.isPresented },
            uncovered: { presenter.uncovered.append($0) },
            ended: { presenter.ended += 1 })
        return handOff
    }

    /// With no view drawing the panel, its way into the source ends as it begins: a pull that
    /// went back there was collapsed and then landed (two new pulls), where one dropped at
    /// once was only ended (one).
    private func wentBackIntoTheSource(_ pull: PlayerPull, from token: Int) -> Bool {
        pull.token == token + 2 && !pull.isActive
    }

    @Test func aHandOffWhoseSheetNeverCameGoesBackIntoTheSource() {
        let presenter = Presenter()
        let handOff = handOff(presenter)
        handOff.pull.expand(geometry, to: .compact)
        handOff.pull.top = geometry.top(for: .compact)
        let token = handOff.pull.token
        handOff.recover()
        #expect(wentBackIntoTheSource(handOff.pull, from: token))
        #expect(presenter.ended == 1)
        #expect(presenter.uncovered.isEmpty)
    }

    @Test func aHandOffWhoseSheetCameGivesTheSheetBack() {
        let presenter = Presenter()
        presenter.isPresented = true
        let handOff = handOff(presenter)
        handOff.pull.expand(geometry, to: .large)
        handOff.lastDetent = .large
        let token = handOff.pull.token
        handOff.recover()
        #expect(handOff.pull.token == token + 1 && !handOff.pull.isActive)
        #expect(presenter.ended == 1)
        #expect(presenter.uncovered == [.large])
    }

    @Test func aCloseThatNeverLandedEnds() {
        let presenter = Presenter()
        let handOff = handOff(presenter)
        handOff.pull.collapse(geometry, from: geometry.top(for: .compact))
        handOff.recover()
        #expect(!handOff.pull.isActive)
        #expect(presenter.ended == 1)
    }

    @Test func aSheetGoneUnderAFingerEndsItsPanel() {
        let presenter = Presenter()
        presenter.isPresented = true
        let handOff = handOff(presenter)
        handOff.dragBegan(geometry, frame: CGRect(x: 8, y: 620, width: 386, height: 246))
        #expect(handOff.followsDrag && handOff.pull.isDragging)
        presenter.isPresented = false
        handOff.sheetGone()
        #expect(!handOff.pull.isActive)
        #expect(!handOff.followsDrag)
        #expect(presenter.ended == 1)
    }

    @Test func aSheetGoneUnderALetGoPanelSendsItBackIntoTheSource() {
        let presenter = Presenter()
        let handOff = handOff(presenter)
        handOff.pull.begin(geometry, top: geometry.top(for: .compact))
        _ = handOff.pull.release(velocity: 0)
        #expect(handOff.pull.settling == .compact)
        let token = handOff.pull.token
        handOff.sheetGone()
        #expect(wentBackIntoTheSource(handOff.pull, from: token))
        #expect(presenter.ended == 1)
    }

    /// A book's opening the test lets finish.
    private func opening() -> (task: Task<Void, Never>, finish: () -> Void) {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let task = Task { for await _ in stream {} }
        return (task, { continuation.finish() })
    }

    /// A pull let go at compact whose book opened only after the panel gave up waiting (the
    /// hand-off limit, run here at once) and went back into the source.
    private func pullPastItsWait(_ handOff: PlayerSheetHandOff, opening: Task<Void, Never>) {
        handOff.begin(geometry, top: geometry.top(for: .compact), opening: opening)
        handOff.release(velocity: 0)
        handOff.recover()
    }

    @Test func aPullPastItsWaitGetsItsSheetOnceTheBookIsOpen() async {
        let presenter = Presenter()
        let handOff = handOff(presenter)
        let (opening, finish) = opening()
        pullPastItsWait(handOff, opening: opening)
        #expect(!handOff.pull.isActive)
        #expect(presenter.slid.isEmpty)
        finish()
        await opening.value
        try? await Task.sleep(for: .milliseconds(100))
        #expect(presenter.slid == [.compact])
    }

    @Test func aPullPastItsWaitAsksNothingOnceTheSourceWasAskedAgain() async {
        let presenter = Presenter()
        let handOff = handOff(presenter)
        let (opening, finish) = opening()
        pullPastItsWait(handOff, opening: opening)
        // Another pull, taken back into the source.
        handOff.begin(geometry, top: geometry.capsule.minY)
        handOff.pull.end()
        finish()
        await opening.value
        try? await Task.sleep(for: .milliseconds(100))
        #expect(presenter.slid.isEmpty)
    }

    @Test func aTapsExpansionEndedMeanwhileGoesNowhere() async {
        let presenter = Presenter()
        let handOff = handOff(presenter)
        handOff.expand(geometry, to: .compact)
        #expect(handOff.pull.top == geometry.capsule.minY)
        handOff.pull.end()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!handOff.pull.isActive)
        #expect(handOff.pull.top == nil)
    }

    // MARK: The player asked for

    /// The close button's close from the large height: its panel is on its way back into the
    /// source (with no view drawing it, it lands a frame on).
    private func close(_ handOff: PlayerSheetHandOff) {
        #expect(handOff.close(geometry, swiped: nil, sheetTop: geometry.top(for: .large)))
        #expect(handOff.pull.settling == .dismiss)
    }

    @Test func thePlayerAskedForWithNoPullComesAtOnce() {
        let handOff = handOff(Presenter())
        let opened = Opened()
        handOff.playerAsked { opened.log.append("opened") }
        #expect(opened.log == ["opened"])
    }

    @Test func thePlayerAskedForWhileItComesAsksForNothingMore() async {
        let handOff = handOff(Presenter())
        let opened = Opened()
        handOff.expand(geometry, to: .large)
        handOff.playerAsked { opened.log.append("expanding") }
        handOff.begin(geometry, top: geometry.compactTop)
        handOff.playerAsked { opened.log.append("under a finger") }
        handOff.release(velocity: 0)
        #expect(handOff.pull.settling == .compact)
        handOff.playerAsked { opened.log.append("waiting for its sheet") }
        handOff.recover()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(!handOff.pull.isActive)
        #expect(opened.log.isEmpty)
    }

    /// Asked for twice while a close's panel goes back: once, with the panel back.
    @Test func thePlayerAskedForDuringACloseComesOnceThePanelIsBack() async {
        let handOff = handOff(Presenter())
        let opened = Opened()
        close(handOff)
        for _ in 0..<2 {
            handOff.playerAsked { opened.log.append(handOff.pull.isActive ? "over the panel" : "after it") }
        }
        #expect(opened.log.isEmpty)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(opened.log == ["after it"])
    }

    @Test func thePlayerAskedForDuringACloseGivesWayToTheSourceAskedAgain() async {
        let handOff = handOff(Presenter())
        let opened = Opened()
        close(handOff)
        handOff.playerAsked { opened.log.append("opened") }
        handOff.begin(geometry, top: geometry.capsule.minY)
        handOff.release(velocity: 0)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(opened.log.isEmpty)
        #expect(!handOff.pull.isActive)
    }

    @Test func thePlayerAskedForDuringACloseGivesWayToASheetThatCame() async {
        let presenter = Presenter()
        let handOff = handOff(presenter)
        let opened = Opened()
        close(handOff)
        handOff.playerAsked { opened.log.append("opened") }
        presenter.isPresented = true
        try? await Task.sleep(for: .milliseconds(200))
        #expect(opened.log.isEmpty)
    }

    @Test func thePlayerAskedForDuringACloseGivesWayToThePresenterGoing() async {
        let handOff = handOff(Presenter())
        let opened = Opened()
        close(handOff)
        handOff.playerAsked { opened.log.append("opened") }
        handOff.host = PlayerSheetHandOff.Host()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(opened.log.isEmpty)
    }

    /// The close lands before its request's turn comes, and the player is asked for again,
    /// with no pull: that one comes now, and the one asked for during the close never.
    @Test func thePlayerAskedForDuringACloseGivesWayToOneAskedForAfterTheLanding() async {
        let handOff = handOff(Presenter())
        let opened = Opened()
        close(handOff)
        handOff.playerAsked { opened.log.append("during") }
        handOff.recover()
        #expect(!handOff.pull.isActive)
        handOff.playerAsked {
            opened.log.append("after")
            handOff.expand(geometry, to: .large)
        }
        try? await Task.sleep(for: .milliseconds(200))
        #expect(opened.log == ["after"])
    }

    /// The player asked for during a close expands once the panel is back; its sheet can't
    /// come, and the panel goes back into the source again, asking for nothing more.
    @Test func thePlayerAskedForDuringACloseComesOnceIfItsSheetCantCome() async {
        let presenter = Presenter()
        let handOff = handOff(presenter)
        let opened = Opened()
        close(handOff)
        handOff.playerAsked {
            opened.log.append("opened")
            handOff.expand(geometry, to: .large)
            presenter.blocksSheet = true
        }
        try? await Task.sleep(for: .milliseconds(300))
        #expect(opened.log == ["opened"])
        #expect(!handOff.pull.isActive)
    }

    // MARK: The hidden sheet

    /// A sheet hidden under the panel is not modal, so the system leaves the panel's glass as it
    /// is; it is modal again as it shows. One nonmodal already stays as it is.
    @Test(arguments: [nil, UISheetPresentationController.Detent.Identifier.medium])
    func aHiddenSheetIsNotModal(undimmed: UISheetPresentationController.Detent.Identifier?) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let root = UIViewController(), content = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        let sheet = try #require(content.sheetPresentationController)
        sheet.detents = [.medium(), .large()]
        sheet.largestUndimmedDetentIdentifier = undimmed
        await withCheckedContinuation { continuation in
            root.present(content, animated: false) { continuation.resume() }
        }
        let reveal = PlayerSheetReveal()
        reveal.isPending = true
        reveal.sheetAdded(content)
        if #available(iOS 26, *) {
            #expect(sheet.largestUndimmedDetentIdentifier == undimmed ?? .large)
        } else {
            // No glass to keep.
            #expect(sheet.largestUndimmedDetentIdentifier == undimmed)
        }
        reveal.show()
        #expect(sheet.largestUndimmedDetentIdentifier == undimmed)
        content.dismiss(animated: false)
    }

    // MARK: The sheet settling

    /// With no sheet on screen (here, none at all), the wait for it says so at once.
    @Test func aSheetThatIsNotThereHasNotSettled() async {
        #expect(await PlayerSheetReveal().sheetSettled() == false)
    }

    /// A pull let go at compact whose hidden sheet reported itself on screen (no sheet here:
    /// the wait finds none, as for one gone).
    private func pullAwaitingItsSheet(_ handOff: PlayerSheetHandOff) -> Int {
        handOff.pull.begin(geometry, top: geometry.top(for: .compact))
        _ = handOff.pull.release(velocity: 0)
        handOff.sheetShown()
        return handOff.pull.token
    }

    @Test func aSheetTurnedOffBeforeItShowedIsLeftToItsDismissal() async {
        let presenter = Presenter()
        let handOff = handOff(presenter)
        let token = pullAwaitingItsSheet(handOff)
        try? await Task.sleep(for: .milliseconds(100))
        // The panel keeps its place, not ended in a frame...
        #expect(handOff.pull.isCurrent(token) && handOff.pull.settling == .compact)
        #expect(presenter.ended == 0)
        // ...until the dismissal's report sends it back into the source.
        handOff.sheetGone()
        #expect(wentBackIntoTheSource(handOff.pull, from: token))
        #expect(presenter.ended == 1)
    }

    /// Also shows that the wait runs here (the frames tick), so the test above can't pass
    /// for nothing.
    @Test func aSheetWhosePresentationIsOnTakesThePanelsPlaceSettledOrNot() async {
        let presenter = Presenter()
        presenter.isPresented = true
        let handOff = handOff(presenter)
        let token = pullAwaitingItsSheet(handOff)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!handOff.pull.isActive && handOff.pull.token == token + 1)
        #expect(presenter.ended == 1 && presenter.uncovered.isEmpty)
    }

    @Test func aDraggedSheetIsHandedBackWhileItsPresentationIsOn() async {
        let presenter = Presenter()
        presenter.isPresented = true
        let handOff = handOff(presenter)
        handOff.dragBegan(geometry, frame: CGRect(x: 8, y: 620, width: 386, height: 246))
        handOff.reveal.onDragEnded?(0, false)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(presenter.uncovered == [.compact])
        #expect(!handOff.pull.isActive && !handOff.followsDrag && presenter.ended == 1)
    }

    @Test func aDraggedSheetTurnedOffMeanwhileIsLeftToItsDismissal() async {
        let presenter = Presenter()
        presenter.isPresented = true
        let handOff = handOff(presenter)
        handOff.dragBegan(geometry, frame: CGRect(x: 8, y: 620, width: 386, height: 246))
        handOff.reveal.onDragEnded?(0, false)
        // Turned off before the wait's task runs (it runs once this test suspends).
        presenter.isPresented = false
        let token = handOff.pull.token
        try? await Task.sleep(for: .milliseconds(100))
        #expect(presenter.uncovered.isEmpty && presenter.ended == 0)
        #expect(handOff.followsDrag && handOff.pull.isCurrent(token))
        handOff.sheetGone()
        #expect(wentBackIntoTheSource(handOff.pull, from: token))
        #expect(presenter.ended == 1)
    }

    /// Open in Reader (decision 134): the sheet's presentation goes as its picture slides away;
    /// with no sheet on screen to picture, the system dismisses it its own way.
    @Test func theSheetGoesAsItsPictureSlidesAway() {
        let presenter = Presenter()
        presenter.isPresented = true
        let handOff = handOff(presenter)
        handOff.host.dismiss = { presenter.isPresented = false }
        #expect(handOff.reveal.slideAway(glass: nil, page: .white) == nil)
        #expect(presenter.isPresented)
        handOff.reveal.onSlidingAway?()
        #expect(!presenter.isPresented)
    }

    /// Open in Reader over another book's reader keeps its cover; any other opening is a new one.
    @Test func aBookOpenedInPlaceKeepsTheReadersCover() {
        let first = ReaderRoute(bookID: "a")
        let second = ReaderRoute(bookID: "b", replacing: first)
        #expect(second.bookID == "b")
        #expect(second.id == first.id)
        #expect(second != first)
        #expect(ReaderRoute(bookID: "b").id != first.id)
    }
}
