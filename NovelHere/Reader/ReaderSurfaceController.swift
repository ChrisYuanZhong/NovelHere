import ReaderLayout
import UIKit

/// What the two surfaces' view controllers (`PagedReaderController`, `ScrollReaderController`)
/// share: whether the model drives them, the marks' colors, where the text goes on the
/// screen, and where text counts as on screen.
protocol ReaderSurfaceController: UIViewController {
    var reader: ReaderModel { get }
    var style: ReaderTextStyle? { get }
    var chrome: ReaderChrome { get }
}

extension ReaderSurfaceController {
    /// The model drives this surface while it is the one on screen.
    var isAttached: Bool { reader.surface === self }

    /// The colors of the sentence read aloud, a search hit and a selection on this theme.
    var markColors: ReaderMarkColors? { style.map { ReaderMarkColors($0.palette) } }

    /// The window's safe area, its top at the status bar's place whether that shows or not
    /// (`StatusBarPlace`: an iPad's safe area takes the status bar in only while it shows),
    /// which the text stays inside whether the bars show or not (showing them never moves
    /// the text, nor lays it out again); while they stay shown (VoiceOver), the view's own,
    /// which leaves the top bar out too, and the bottom bar's band
    /// (`ReaderChrome.pinnedBottomInset`: it floats over this view and leaves its safe area
    /// alone).
    func textInsets(in window: UIWindow) -> UIEdgeInsets {
        let windows = StatusBarPlace.insets(of: window)
        guard chrome.barsPinned else { return windows }
        let own = view.safeAreaInsets
        return UIEdgeInsets(
            top: max(own.top, windows.top), left: max(own.left, windows.left),
            bottom: max(own.bottom, windows.bottom, chrome.pinnedBottomInset), right: max(own.right, windows.right))
    }

    /// Where text counts as on screen now, and the band read-along follows in (`ReadableBand`),
    /// in the view's y: above the reader's player sheet while it covers part of the text
    /// (`playerSheetTop`).
    var readableBand: Range<CGFloat> {
        let base = baseReadableBand
        guard let sheetTop = playerSheetTop(over: base) else { return base }
        return readableBand(sheetTop: sheetTop)
    }

    /// The readable band as if no player sheet were up.
    var baseReadableBand: Range<CGFloat> { readableBand(sheetTop: nil) }

    /// The reader's player sheet's top, in the view's y, while it covers the lower part of
    /// the text over `base` (`SheetCover`; its frame comes in window points,
    /// `ReaderModel.playerSheetFrame`); nil when no sheet is up or it does not count.
    func playerSheetTop(over base: Range<CGFloat>) -> CGFloat? {
        guard let frame = reader.playerSheetFrame else { return nil }
        return SheetCover.top(of: view.convert(frame, from: nil), in: view.bounds.size, over: base)
    }

    /// Not under the status bar's place either, shown or not (`StatusBarPlace`, decision 54).
    private func readableBand(sheetTop: CGFloat?) -> Range<CGFloat> {
        ReadableBand.of(
            height: view.bounds.height, viewInsets: view.safeAreaInsets,
            windowInsets: view.window.map { StatusBarPlace.insets(of: $0) } ?? view.safeAreaInsets,
            bottomBarInset: chrome.bottomBarInset, sheetTop: sheetTop)
    }
}

extension ChapterText {
    /// The characters of `range` as VoiceOver reads them and Copy copies them: a picture's
    /// placeholder (U+FFFC) left out. The range is kept inside the text.
    func spokenText(_ range: Range<Int>) -> String {
        let units = string.string as NSString
        let lower = min(max(range.lowerBound, 0), units.length)
        let upper = min(max(range.upperBound, lower), units.length)
        return units.substring(with: NSRange(lower..<upper)).replacingOccurrences(of: "\u{FFFC}", with: "")
    }

    /// The characters of `range` as VoiceOver reads them on the page: each picture shown
    /// read as the book describes it, or as "Image" when it does not (a placeholder with
    /// no picture shown is left out, as in `spokenText`). The read-aloud voice never hears
    /// these (PLAN 6).
    func accessibilityText(_ range: Range<Int>) -> String {
        let units = string.string as NSString
        let lower = min(max(range.lowerBound, 0), units.length)
        let upper = min(max(range.upperBound, lower), units.length)
        var result = ""
        var start = lower
        while start < upper {
            let found = units.range(of: "\u{FFFC}", options: .literal, range: NSRange(start..<upper))
            guard found.location != NSNotFound else { break }
            result += units.substring(with: NSRange(start..<found.location))
            if let picture = pictures[found.location] {
                let description = picture.altText
                    ?? String(localized: "Image", comment: "VoiceOver: a picture in the book's text that has no description (图片).")
                result += " \(description) "
            }
            start = found.location + 1
        }
        if start < upper { result += units.substring(with: NSRange(start..<upper)) }
        return result
    }
}

extension Pagination {
    /// The index of the page with this range, found by its first character
    /// (`pageIndex(containing:)`, a binary search); nil when no page here has it.
    func index(of range: Range<Int>) -> Int? {
        guard let index = pageIndex(containing: range.lowerBound), pages[index].range == range else { return nil }
        return index
    }
}
