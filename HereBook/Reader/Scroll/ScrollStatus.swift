import Foundation

/// What VoiceOver says after a scroll of the scrolling text (`UIAccessibility` `.pageScrolled`):
/// the chapter's title when the scroll entered another chapter that has one, else how far into
/// the chapter the place is, as a percent. VoiceOver takes a status repeated after a scroll
/// for the edge of the content (UIKit, UIAccessibilityPageScrolledNotification), so the
/// percent carries as many decimals as it takes for one band's move to change it: none in a
/// chapter of a few pages, one or two in a chapter of 100,000 characters. No new words: a
/// title is the book's, a percent is formatted.
enum ScrollStatus {
    /// - Parameters:
    ///   - title: the place's chapter's title when the scroll entered that chapter; nil when
    ///     it stayed in its chapter.
    ///   - offset: the place in its chapter, `length` the chapter's length.
    ///   - step: about how far a band's move goes, in characters (those on screen).
    ///   - last: the status said before, which this one must not repeat.
    static func text(title: String?, offset: Int, length: Int, step: Int, last: String?) -> String {
        if let title, !title.isEmpty { return title }
        let share = Double(min(max(offset, 0), max(length, 1))) / Double(max(length, 1))
        // A band moves `step` of `length`: decimals enough that it moves the last one by two.
        let stepPercent = 100 * Double(max(step, 1)) / Double(max(length, 1))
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
        share.formatted(.percent.precision(.fractionLength(digits)))
    }
}
