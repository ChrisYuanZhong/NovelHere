import ListeningCoordinator
import Testing
@testable import NovelHere

/// What PLAN 8's `PlayBook` opens before it plays.
struct PlayPlanTests {
    @Test func continueWithNoBookPlaysTheOpenBookWhereItIs() throws {
        let plan = try PlayPlan(book: nil, start: .whereLeftOff, openBookID: "a")
        #expect(plan.opening == nil)
    }

    @Test func continueNamingTheOpenBookDoesNotOpenItAgain() throws {
        let plan = try PlayPlan(book: "a", start: .whereLeftOff, openBookID: "a")
        #expect(plan.opening == nil)
    }

    @Test func anotherBookIsOpenedAtItsListeningPosition() throws {
        let plan = try PlayPlan(book: "b", start: .whereLeftOff, openBookID: "a")
        #expect(plan.opening == PlayPlan.Opening(bookID: "b", position: .resume))
    }

    @Test func aBookIsOpenedWhenNoneIsOpen() throws {
        let plan = try PlayPlan(book: "b", start: .whereLeftOff, openBookID: nil)
        #expect(plan.opening == PlayPlan.Opening(bookID: "b", position: .resume))
    }

    @Test func theStartOfTheChapterOrBookOpensTheCurrentBookThere() throws {
        let chapter = try PlayPlan(book: nil, start: .chapterStart, openBookID: "a")
        #expect(chapter.opening == PlayPlan.Opening(bookID: "a", position: .chapterStart))
        let book = try PlayPlan(book: "a", start: .bookStart, openBookID: "a")
        #expect(book.opening == PlayPlan.Opening(bookID: "a", position: .bookStart))
    }

    /// Nothing is guessed: with no book named and none open, nothing plays (and nothing is
    /// bought for a book the listener did not ask for).
    @Test func noBookNamedAndNoneOpenIsAnError() {
        #expect(throws: IntentFailure.playback(.noBookOpen)) {
            try PlayPlan(book: nil, start: .whereLeftOff, openBookID: nil)
        }
    }
}
