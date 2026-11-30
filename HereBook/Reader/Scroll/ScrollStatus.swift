import Foundation

/// What VoiceOver says after a scroll of the scrolling text (`UIAccessibility` `.pageScrolled`):
/// the chapter's title when the scroll entered another chapter that has one, else how far into
/// the chapter the place is, as a percent: the chapter's shown fraction, the measure the
/// scrubber's label and "Position in Chapter" use (design.md §1.6), rounded down, so "100%"
/// is said only at the very end. VoiceOver takes a status repeated after a scroll for the
/// edge of the content (UIKit, UIAccessibilityPageScrolledNotification), so the percent
/// carries as many decimals as it takes for one band's move to change it: none in a chapter
/// of a few pages, one or two in a chapter of 100,000 characters. No new words: a title is
/// the book's, a percent is formatted.
enum ScrollStatus {
    /// - Parameters:
    ///   - title: the place's chapter's title when the scroll entered that chapter; nil when
    ///     it stayed in its chapter.
    ///   - share: how far into its chapter the place is, 0...1 (the shown fraction).
    ///   - step: about how far a band's move goes, as a share of the chapter.
    ///   - last: the status said before, which this one must not repeat.
    static func text(title: String?, share: Double, step: Double, last: String?) -> String {
        if let title, !title.isEmpty { return title }
        let share = min(max(share, 0), 1)
        // A band moves `step` of the chapter: decimals enough that it moves the last one by two.
        let stepPercent = 100 * min(max(step, 1e-9), 1)
        var digits = min(max(Int((log10(2 / stepPercent)).rounded(.up)), 0), maximumDigits)
        var status = percent(share, digits: digits)
        while status == last, digits < maximumDigits {
            digits += 1
            status = percent(share, digits: digits)
        }
        return status
    }

    /// Decimals a percent never goes past: a hundred-thousandth of a chapter.
    static let maximumDigits = 3

    private static func percent(_ share: Double, digits: Int) -> String {
        share.formatted(.percent.precision(.fractionLength(digits)).rounded(rule: .down))
    }
}
