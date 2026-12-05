import CoreGraphics
import Testing
@testable import HereBook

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
    }

    private func handOff(_ presenter: Presenter) -> PlayerSheetHandOff {
        let handOff = PlayerSheetHandOff()
        handOff.host = PlayerSheetHandOff.Host(
            canPresent: { !presenter.isPresented },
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
}
