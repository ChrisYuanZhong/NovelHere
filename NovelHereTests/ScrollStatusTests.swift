import Foundation
import Testing
@testable import NovelHere

/// What VoiceOver says after a scroll: the chapter's shown fraction rounded down, never the
/// same status twice in a row, which it would take for the edge of the text.
struct ScrollStatusTests {
    /// A 100,000-character chapter read a band of about 270 characters at a time.
    @Test func consecutiveBandsOfALongChapterSayDifferentThings() {
        var last: String?
        var said: [String] = []
        for band in 0..<370 {
            let status = ScrollStatus.text(
                title: nil, share: Double(band * 270) / 100_000, step: 270.0 / 100_000, last: last)
            #expect(status != last, "band \(band): \(status)")
            said.append(status)
            last = status
        }
        #expect(said.count == 370)
    }

    @Test func aShortChapterSaysWholePercents() {
        #expect(ScrollStatus.text(title: nil, share: 0.25, step: 0.08, last: nil) == 0.25.formatted(.percent))
    }

    /// The share is rounded down: 99.6% of a chapter is not its end.
    @Test func thePercentIsRoundedDown() {
        #expect(ScrollStatus.text(title: nil, share: 0.996, step: 0.08, last: nil) == 0.99.formatted(.percent))
        #expect(ScrollStatus.text(title: nil, share: 0.259, step: 0.08, last: nil) == 0.25.formatted(.percent))
        #expect(ScrollStatus.text(title: nil, share: 1, step: 0.08, last: nil) == 1.0.formatted(.percent))
        // With a decimal, rounded down at that decimal too.
        let tenth = ScrollStatus.text(title: nil, share: 0.12349, step: 0.004, last: nil)
        #expect(tenth == 0.123.formatted(.percent.precision(.fractionLength(1))))
    }

    /// The same share as before still says something new (the edge is not reached).
    @Test func aRepeatTakesAnotherDecimal() {
        let first = ScrollStatus.text(title: nil, share: 0.25, step: 0.08, last: nil)
        let second = ScrollStatus.text(title: nil, share: 0.2504, step: 0.08, last: first)
        #expect(second != first)
        #expect(second == 0.2504.formatted(.percent.precision(.fractionLength(1)).rounded(rule: .down)))
    }

    @Test func outOfRangeSharesAreKeptToTheChapter() {
        #expect(ScrollStatus.text(title: nil, share: -0.2, step: 0.08, last: nil) == 0.0.formatted(.percent))
        #expect(ScrollStatus.text(title: nil, share: 1.4, step: 0.08, last: nil) == 1.0.formatted(.percent))
    }

    @Test func enteringAChapterSaysItsTitleUnlessItHasNone() {
        #expect(ScrollStatus.text(title: "第五章", share: 0, step: 0.1, last: nil) == "第五章")
        #expect(ScrollStatus.text(title: "", share: 0, step: 0.1, last: nil) == 0.0.formatted(.percent))
    }
}
