import Foundation
import ReaderLayout

/// Where the text is in the chapter on screen, as a surface reports it (design.md §1.7):
/// what the scrubber starts from and grows with, and what VoiceOver's "Position in Chapter"
/// item reads. Pure.
///
/// In pages, the paged reader's rule (`PageViewController.updateFooter`): a page number only
/// once the pages start at the chapter's start, a count only once all of them are known, and
/// meanwhile an estimate for the dot's scale. In fractions, the scrolling reader's range.
struct ScrubSpan: Equatable {
    let unit: ScrubTracker.Unit
    let chapterIndex: Int
    /// Pages: the page shown, nil while its number is not known; fraction: 0...1 of the
    /// chapter's range.
    var position: Double?
    /// Pages: the estimated pages − 1; fraction: 1, or 0 when the chapter fits the screen.
    var upperBound: Double
    /// Pages: the known pages − 1; fraction: the upper bound.
    var reachable: Double
    /// Pages: once all of them are known.
    var pageCount: Int?
    /// Fraction: the label's measure (design.md §1.6), the range's fraction while the
    /// chapter's column is complete, else the place's share of the chapter's text.
    var shownFraction: Double?
    var startIsFinal: Bool
    var endIsFinal: Bool
    /// Infinite scrolling can extend the scrub range to include the current offset
    /// even when the chapter itself fits on one screen.
    var fitsReadingBand = false

    func supportsTutorial(in chapter: Int) -> Bool {
        chapterIndex == chapter && reachable > 0 && !fitsReadingBand
    }

    /// Heading boundaries need not coincide with page breaks. Include both
    /// boundary pages so no text becomes unreachable.
    static func sectionPages(chapter: Int, pagination: Pagination, shown: Range<Int>, section: Range<Int>?) -> (span: ScrubSpan, base: Int) {
        let full = pages(chapter: chapter, pagination: pagination, shown: shown)
        guard let section, !section.isEmpty, let current = pagination.index(of: shown),
              let first = pagination.pageIndex(containing: section.lowerBound), first <= current else { return (full, 0) }
        let last = pagination.pageIndex(containing: section.upperBound - 1)
        let end = max(current, last ?? (pagination.pages.count - 1))
        var span = full
        span.startIsFinal = true
        span.endIsFinal = last != nil
        span.position = Double(current - first)
        span.reachable = Double(end - first)
        span.upperBound = span.reachable
        span.pageCount = last == nil ? nil : end - first + 1
        return (span, first)
    }

    /// The span of a paged chapter with the page `shown` (its text range) on screen.
    static func pages(chapter: Int, pagination: Pagination, shown: Range<Int>) -> ScrubSpan {
        let pages = pagination.pages
        let startsAtZero = pages.first?.range.lowerBound == 0
        let index = pagination.index(of: shown)
        guard startsAtZero, let index else {
            // The pages run around an anchor (a new layout): the page's number is not known.
            return ScrubSpan(
                unit: .pages, chapterIndex: chapter, position: nil, upperBound: 0, reachable: 0, pageCount: nil,
                shownFraction: nil, startIsFinal: false, endIsFinal: false)
        }
        let known = pages.count
        if pagination.isComplete {
            let last = Double(max(known - 1, 0))
            return ScrubSpan(
                unit: .pages, chapterIndex: chapter, position: Double(index), upperBound: last, reachable: last,
                pageCount: known, shownFraction: nil, startIsFinal: true, endIsFinal: true)
        }
        // The rest of the chapter at the mean length of the pages known so far.
        let laidOut = max((pages.last?.range.upperBound ?? 0) - (pages.first?.range.lowerBound ?? 0), 1)
        let meanLength = Double(laidOut) / Double(max(known, 1))
        let estimate = max(known, Int((Double(pagination.chapterLength) / meanLength).rounded(.up)))
        return ScrubSpan(
            unit: .pages, chapterIndex: chapter, position: Double(index), upperBound: Double(max(estimate - 1, 0)),
            reachable: Double(max(known - 1, 0)), pageCount: nil, shownFraction: nil, startIsFinal: true,
            endIsFinal: false)
    }

    /// The span of a chapter in the scrolling reader: `position` is the fraction of the
    /// range (`upperBound` 0 when the chapter fits the screen), `shownFraction` the label's
    /// measure.
    static func fraction(
        chapter: Int, position: Double, fits: Bool, shownFraction: Double, startIsFinal: Bool, endIsFinal: Bool
    ) -> ScrubSpan {
        let upper: Double = fits ? 0 : 1
        return ScrubSpan(
            unit: .fraction, chapterIndex: chapter, position: fits ? 0 : min(max(position, 0), 1), upperBound: upper,
            reachable: upper, pageCount: nil, shownFraction: min(max(shownFraction, 0), 1), startIsFinal: startIsFinal,
            endIsFinal: endIsFinal)
    }

    /// The label at rest: "12 / 40", "12 / …", "… / …", or "35%".
    var label: String {
        switch unit {
        case .pages: label(page: position.map { Int($0.rounded()) })
        case .fraction: Self.percent(shownFraction ?? position ?? 0, fits: upperBound == 0)
        }
    }

    /// The paged label with `page` (an index) shown: "12 / 40", with "…" for what is not
    /// known. The figures are the locale's, as the page's footer writes them.
    func label(page: Int?) -> String {
        "\(Self.figure(page.map { $0 + 1 })) / \(Self.figure(pageCount))"
    }

    /// VoiceOver's value at rest: "Page 12 of 40", "Page 12", or the percent; nil while the
    /// page's number is not known.
    var accessibilityValue: String? {
        switch unit {
        case .pages: accessibilityValue(page: position.map { Int($0.rounded()) })
        case .fraction: label
        }
    }

    /// VoiceOver's value with `page` (an index) shown.
    func accessibilityValue(page: Int?) -> String? {
        guard let page else { return nil }
        guard let pageCount else { return String(localized: "Page \(page + 1)") }
        return String(localized: "Page \(page + 1) of \(pageCount)")
    }

    /// A share of the chapter, rounded down: "100%" only at the very end, and for a chapter
    /// that fits the screen.
    static func percent(_ fraction: Double, fits: Bool = false) -> String {
        let shown = fits ? 1 : min(max(fraction, 0), 1)
        return shown.formatted(.percent.precision(.fractionLength(0)).rounded(rule: .down))
    }

    private static func figure(_ value: Int?) -> String {
        value.map { $0.formatted() } ?? "…"
    }
}
