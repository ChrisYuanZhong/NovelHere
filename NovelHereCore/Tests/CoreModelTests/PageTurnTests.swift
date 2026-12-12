import Testing
import CoreModel

/// The page turns (PLAN 4.5, the owner's decision of 2026-11-29): five, in the order the
/// appearance sheet lists them, the last two scrolling.
@Suite struct PageTurnTests {
    @Test func theFivePageTurnsComeInTheSheetsOrder() {
        #expect(PageTurn.allCases == [.slide, .curl, .none, .scroll, .infiniteScroll])
        #expect(PageTurn.allCases.map(\.rawValue) == ["slide", "curl", "none", "scroll", "infiniteScroll"])
    }

    @Test func onlyTheTwoScrollsScroll() {
        #expect(PageTurn.allCases.filter(\.scrolls) == [.scroll, .infiniteScroll])
    }
}
