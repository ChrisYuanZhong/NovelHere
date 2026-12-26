import ListeningCoordinator
import Testing
@testable import NovelHere

/// What PLAN 8's `PlayBook` opens before it plays.
struct PlayPlanTests {
    @Test func continueWithNoBookPlaysTheOpenBookWhereItIs() throws {
        let progress = try ContinuePlan(openBookID: "a", activeBookID: "a", isPlaying: false, positions: [:], books: ["a"])
        let plan = PlayPlan(progress: progress, start: .whereLeftOff)
        #expect(plan.opening == nil)
    }

    @Test func continueNamingTheOpenBookDoesNotOpenItAgain() throws {
        let plan = PlayPlan(book: "a", start: .whereLeftOff, openBookID: "a")
        #expect(plan.opening == nil)
    }

    @Test func anotherBookIsOpenedAtItsListeningPosition() throws {
        let plan = PlayPlan(book: "b", start: .whereLeftOff, openBookID: "a")
        #expect(plan.opening == PlayPlan.Opening(bookID: "b", position: .resume))
    }

    @Test func aBookIsOpenedWhenNoneIsOpen() throws {
        let plan = PlayPlan(book: "b", start: .whereLeftOff, openBookID: nil)
        #expect(plan.opening == PlayPlan.Opening(bookID: "b", position: .resume))
    }

    @Test func theStartOfTheChapterOrBookOpensTheCurrentBookThere() throws {
        let progress = try ContinuePlan(openBookID: nil, activeBookID: "a", isPlaying: false, positions: [:], books: ["a"])
        let chapter = PlayPlan(progress: progress, start: .chapterStart)
        #expect(chapter.opening == PlayPlan.Opening(bookID: "a", position: .chapterStart))
        let book = PlayPlan(book: "a", start: .bookStart, openBookID: "a")
        #expect(book.opening == PlayPlan.Opening(bookID: "a", position: .bookStart))
    }

    @MainActor @Test func toggleResolvesProgressUnlessThePlayerHasALiveTarget() {
        let book = OpenBook(bookID: "a", title: "Book", author: nil, chapterCount: 3)
        #expect(!TogglePlayPauseIntent.usesLivePlayer(.init(state: .idle)))
        var snapshot = NowPlayingSnapshot(book: book, state: .paused, activeBookID: "b")
        #expect(!TogglePlayPauseIntent.usesLivePlayer(snapshot))
        snapshot.activeBookID = "a"
        #expect(TogglePlayPauseIntent.usesLivePlayer(snapshot))
        snapshot.activeBookID = nil
        snapshot.isPlayStarting = true
        #expect(TogglePlayPauseIntent.usesLivePlayer(snapshot))
        #expect(TogglePlayPauseIntent.usesLivePlayer(.init(book: book, state: .playing)))
    }
}
