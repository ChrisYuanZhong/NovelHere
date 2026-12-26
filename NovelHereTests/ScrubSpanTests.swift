import Foundation
import Testing
@testable import NovelHere
import ReaderLayout

/// Where the text is in the chapter, as the scrubber and VoiceOver read it (design.md §1.6,
/// §1.7): the paged footer's rule for numbers, the estimate while pages are still laid out,
/// and percents rounded down.
struct ScrubSpanTests {
    /// `count` pages of 100 characters from `first`, in a chapter of `length` characters.
    static func pagination(first: Int = 0, count: Int, length: Int) -> Pagination {
        Pagination(pages: (0..<count).map { Page(range: (first + $0 * 100)..<(first + ($0 + 1) * 100)) }, chapterLength: length)
    }

    @Test func tutorialWaitsForAReachableSecondPageInTheCurrentChapter() {
        func span(_ count: Int, length: Int) -> ScrubSpan {
            .pages(chapter: 2, pagination: Self.pagination(count: count, length: length), shown: 0..<100)
        }
        #expect(!span(1, length: 100).supportsTutorial(in: 2))
        #expect(!span(1, length: 500).supportsTutorial(in: 2))
        #expect(span(2, length: 500).supportsTutorial(in: 2))
        #expect(!span(2, length: 500).supportsTutorial(in: 3))
    }

    @Test func tutorialIgnoresExtraScrollTravelFromAdjacentChapters() {
        var span = ScrubSpan.fraction(
            chapter: 1, position: 0, fits: false, shownFraction: 0, startIsFinal: true, endIsFinal: true)
        #expect(span.supportsTutorial(in: 1))
        span.fitsReadingBand = true
        #expect(!span.supportsTutorial(in: 1))
    }

    @Test func completePagesFromTheStartGiveTheNumberAndTheCount() {
        let span = ScrubSpan.pages(chapter: 3, pagination: Self.pagination(count: 40, length: 4_000), shown: 1_100..<1_200)
        #expect(span.position == 11)
        #expect(span.upperBound == 39)
        #expect(span.reachable == 39)
        #expect(span.pageCount == 40)
        #expect(span.startIsFinal && span.endIsFinal)
        #expect(span.label == "12 / 40")
        #expect(span.label(page: 0) == "1 / 40")
    }

    @Test func incompletePagesFromTheStartGiveTheNumberAndAnEstimate() {
        let span = ScrubSpan.pages(chapter: 3, pagination: Self.pagination(count: 20, length: 4_000), shown: 1_100..<1_200)
        #expect(span.position == 11)
        #expect(span.reachable == 19)
        #expect(span.upperBound == 39)
        #expect(span.pageCount == nil)
        #expect(span.startIsFinal)
        #expect(!span.endIsFinal)
        #expect(span.label == "12 / …")
    }

    @Test func pagesAroundAnAnchorHaveNoNumber() {
        let span = ScrubSpan.pages(
            chapter: 3, pagination: Self.pagination(first: 500, count: 10, length: 4_000), shown: 800..<900)
        #expect(span.position == nil)
        #expect(span.label == "… / …")
        #expect(span.accessibilityValue == nil)
    }

    @Test func percentsRoundDown() {
        #expect(ScrubSpan.percent(0.996) == 0.99.formatted(.percent.precision(.fractionLength(0))))
        #expect(ScrubSpan.percent(1) == 1.0.formatted(.percent.precision(.fractionLength(0))))
        // A chapter that fits the screen reads 100%.
        let fits = ScrubSpan.fraction(chapter: 0, position: 0, fits: true, shownFraction: 0, startIsFinal: true, endIsFinal: true)
        #expect(fits.label == 1.0.formatted(.percent.precision(.fractionLength(0))))
        #expect(fits.upperBound == 0)
    }

    @Test func theScrollLabelReadsTheShownFraction() {
        let span = ScrubSpan.fraction(
            chapter: 2, position: 0.5, fits: false, shownFraction: 0.351, startIsFinal: true, endIsFinal: false)
        #expect(span.label == 0.35.formatted(.percent.precision(.fractionLength(0))))
        #expect(span.accessibilityValue == span.label)
    }

    @Test func accessibilityValuesUseTheExistingStrings() {
        let complete = ScrubSpan.pages(chapter: 0, pagination: Self.pagination(count: 40, length: 4_000), shown: 1_100..<1_200)
        #expect(complete.accessibilityValue == String(localized: "Page \(12) of \(40)"))
        let partial = ScrubSpan.pages(chapter: 0, pagination: Self.pagination(count: 20, length: 4_000), shown: 1_100..<1_200)
        #expect(partial.accessibilityValue == String(localized: "Page \(12)"))
    }
}

extension ScrubSpanTests {
    @Test func detectedSectionUsesOnlyItsPages() {
        let pagination = Self.pagination(count: 9, length: 900)
        let result = ScrubSpan.sectionPages(chapter: 3, pagination: pagination, shown: 400..<500, section: 245..<610)
        #expect(result.base == 2)
        #expect(result.span.position == 2)
        #expect(result.span.pageCount == 5)
        #expect(result.span.reachable == 4)
        let exact = ScrubSpan.sectionPages(chapter: 3, pagination: pagination, shown: 400..<500, section: 400..<500)
        #expect(exact.span.pageCount == 1)
        #expect(exact.span.reachable == 0)
    }
}
