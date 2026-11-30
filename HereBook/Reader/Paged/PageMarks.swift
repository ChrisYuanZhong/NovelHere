import CoreGraphics
import ReaderLayout
import UIKit

/// What is marked on a page or a scrolling slice, by UTF-16 range in its chapter. Shared
/// by `PageCanvasView` and `ScrollSliceView`, so both draw the marks alike.
struct PageMarks: Equatable {
    /// The sentence read aloud.
    var listening: Range<Int>?
    /// A search hit, for a moment after a jump to it.
    var mark: Range<Int>?
    /// A long-pressed sentence or paragraph while its menu is up.
    var selection: Range<Int>?

    /// The marks in the theme's colors: the listening sentence under a search hit, both
    /// under a selection; the listening sentence underlined too where color alone is not
    /// enough (`ReaderMarkColors.underlinesListening(in:)`).
    func highlights(_ colors: ReaderMarkColors, underlinesListening: Bool) -> [PageHighlight] {
        var highlights: [PageHighlight] = []
        if let listening {
            let underline = underlinesListening ? colors.underline.cgColor : nil
            highlights.append(PageHighlight(range: listening, color: colors.listening.cgColor, underline: underline))
        }
        if let mark { highlights.append(PageHighlight(range: mark, color: colors.search.cgColor)) }
        if let selection { highlights.append(PageHighlight(range: selection, color: colors.selection.cgColor)) }
        return highlights
    }
}
