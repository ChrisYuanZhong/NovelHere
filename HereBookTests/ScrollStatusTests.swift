import Foundation
import Testing
@testable import HereBook

/// What VoiceOver says after a scroll: never the same status twice in a row, which it would
/// take for the edge of the text.
struct ScrollStatusTests {
    /// A 100,000-character chapter read a band of about 270 characters at a time.
    @Test func consecutiveBandsOfALongChapterSayDifferentThings() {
        var last: String?
        var said: [String] = []
        for band in 0..<370 {
            let status = ScrollStatus.text(title: nil, offset: band * 270, length: 100_000, step: 270, last: last)
            #expect(status != last, "band \(band): \(status)")
            said.append(status)
            last = status
        }
        #expect(said.count == 370)
    }

    @Test func aShortChapterSaysWholePercents() {
        #expect(ScrollStatus.text(title: nil, offset: 2_500, length: 10_000, step: 800, last: nil) == 0.25.formatted(.percent))
    }

    /// The same share as before still says something new (the edge is not reached).
    @Test func aRepeatTakesAnotherDecimal() {
        let first = ScrollStatus.text(title: nil, offset: 2_500, length: 10_000, step: 800, last: nil)
        let second = ScrollStatus.text(title: nil, offset: 2_504, length: 10_000, step: 800, last: first)
        #expect(second != first)
    }

    @Test func enteringAChapterSaysItsTitleUnlessItHasNone() {
        #expect(ScrollStatus.text(title: "第五章", offset: 0, length: 3_000, step: 300, last: nil) == "第五章")
        #expect(ScrollStatus.text(title: "", offset: 0, length: 3_000, step: 300, last: nil) == 0.0.formatted(.percent))
    }
}
