import CoreModel
import Foundation
import Testing
@testable import NovelHere

/// Decision 68, C1: the reading progress moves with the user's moves of the text and with
/// following while the voice is heard, not with a reveal of a paused sentence.
struct ReadingProgressKeeperTests {
    static let readTo = TextPosition(chapterIndex: 8, utf16Offset: 120)
    static let paused = TextPosition(chapterIndex: 3, utf16Offset: 400)

    /// Opened at a paused sentence, the book read on since: rests (the opening's, a layout's)
    /// and `placeNow` keep where it was read to.
    @Test func aHeldPlaceSurvivesRestsAndLayouts() {
        var keeper = ReadingProgressKeeper(opened: Self.paused, keeping: Self.readTo)
        #expect(keeper.isHeld)
        #expect(keeper.place == Self.readTo)
        keeper.rested(at: Self.paused, isAudible: false)
        keeper.rested(at: Self.paused, isAudible: false)
        #expect(keeper.place == Self.readTo)
        #expect(keeper.placeNow(live: TextPosition(chapterIndex: 3, utf16Offset: 380)) == Self.readTo)
    }

    /// The user's drag: its rest moves the progress; mid-drag `placeNow` is the live place.
    @Test func theUsersMoveMovesIt() {
        var keeper = ReadingProgressKeeper(opened: Self.paused, keeping: Self.readTo)
        keeper.userMovedText()
        let live = TextPosition(chapterIndex: 3, utf16Offset: 900)
        #expect(keeper.placeNow(live: live) == live)
        let rest = TextPosition(chapterIndex: 3, utf16Offset: 1_000)
        keeper.rested(at: rest, isAudible: false)
        #expect(keeper.place == rest)
        #expect(!keeper.isHeld)
    }

    /// Following the voice while it is heard moves it.
    @Test func anAudibleFollowMovesIt() {
        var keeper = ReadingProgressKeeper(opened: Self.paused, keeping: Self.readTo)
        let followed = TextPosition(chapterIndex: 3, utf16Offset: 420)
        keeper.rested(at: followed, isAudible: true)
        #expect(keeper.place == followed)
        #expect(!keeper.isHeld)
    }

    /// A paused reveal (the headphones, Back to Listening Position) keeps the place before it.
    @Test func aPausedRevealKeepsThePlaceBeforeIt() {
        var keeper = ReadingProgressKeeper(opened: Self.readTo, keeping: nil)
        #expect(!keeper.isHeld)
        let before = TextPosition(chapterIndex: 8, utf16Offset: 200)
        keeper.rested(at: before, isAudible: false)
        keeper.pausedReveal()
        keeper.rested(at: Self.paused, isAudible: false)
        #expect(keeper.place == before)
        #expect(keeper.placeNow(live: Self.paused) == before)
    }

    /// Not held: a rest that only lays the text out again (the same place) follows.
    @Test func notHeldALayoutRestFollows() {
        var keeper = ReadingProgressKeeper(opened: Self.readTo, keeping: nil)
        keeper.rested(at: Self.readTo, isAudible: false)
        #expect(keeper.place == Self.readTo)
        let moved = TextPosition(chapterIndex: 8, utf16Offset: 130)
        keeper.rested(at: moved, isAudible: false)
        #expect(keeper.place == moved)
        #expect(keeper.placeNow(live: nil) == moved)
    }
}

/// Decision 68, C3: the paused sentence a reader keeps for its book.
struct StoredListeningTests {
    static let mark = ListeningMark(chapterIndex: 2, utf16Range: 10..<30, isActive: true)

    @Test func stoppedEmptiesAndAReadBegunBeforeIsNotApplied() {
        var stored = StoredListening()
        let generation = stored.generation
        stored.remember(Self.mark, isOpenHere: true, hasPosition: true)
        #expect(stored.mark == Self.mark.paused)
        stored.stopped()
        #expect(stored.mark == nil)
        stored.read(Self.mark, at: generation)
        #expect(stored.mark == nil)
        // A read begun after the Stop is.
        stored.read(Self.mark, at: stored.generation)
        #expect(stored.mark == Self.mark.paused)
    }

    /// Decision 121: a change of the book's shown text lets the kept sentence go (it may be
    /// cut otherwise) and says where it began in the stored text, where it is read again; a
    /// read begun before the change is not applied.
    @Test func aTextChangeLetsTheSentenceBeReadAgain() {
        var stored = StoredListening()
        let mark = ListeningMark(chapterIndex: 2, utf16Range: 14..<34, storedRange: 10..<30, isActive: true)
        stored.remember(mark, isOpenHere: true, hasPosition: true)
        let before = stored.generation
        #expect(stored.textChanged() == TextPosition(chapterIndex: 2, utf16Offset: 10))
        #expect(stored.mark == nil)
        let again = ListeningMark(chapterIndex: 2, storedRange: 10..<26, isActive: false)
        stored.read(again, at: before)
        #expect(stored.mark == nil)
        stored.read(again, at: stored.generation)
        #expect(stored.mark == again)
        // With none kept there is nothing to read again.
        var empty = StoredListening()
        #expect(empty.textChanged() == nil)
    }

    @Test func aStaleSnapshotWithNoPositionKeepsNothing() {
        var stored = StoredListening()
        stored.remember(Self.mark, isOpenHere: true, hasPosition: false)
        #expect(stored.mark == nil)
    }

    @Test func notOpenHereKeepsNothing() {
        var stored = StoredListening()
        stored.remember(Self.mark, isOpenHere: false, hasPosition: true)
        #expect(stored.mark == nil)
    }

    @Test func aReadDoesNotReplaceTheCoordinatorsSentence() {
        var stored = StoredListening()
        let generation = stored.generation
        stored.remember(Self.mark, isOpenHere: true, hasPosition: true)
        stored.read(ListeningMark(chapterIndex: 9, utf16Range: 0..<4, isActive: false), at: generation)
        #expect(stored.mark == Self.mark.paused)
    }
}
