import CoreGraphics
import ReaderLayout
import UIKit

/// What is marked on a page or a scrolling slice, by UTF-16 range in its chapter. Shared
/// by `PageCanvasView` and `ScrollSliceView`, so both draw the marks alike, in every page
/// turn.
struct PageMarks: Equatable {
    /// The sentence where listening is: read aloud, or where it resumes.
    var listening: Range<Int>?
    /// Listening is paused or stopped there (requests-5 decision 40): its lighter mark.
    var listeningIsPaused = false
    /// A search hit, for a moment after a jump to it.
    var mark: Range<Int>?
    /// A long-pressed sentence or paragraph while its menu is up.
    var selection: Range<Int>?

    /// The marks of a chapter from the listening sentence (when it is in that chapter) and
    /// the others.
    init(listening sentence: ListeningMark?, chapter: Int, mark: Range<Int>? = nil, selection: Range<Int>? = nil) {
        let isHere = sentence?.chapterIndex == chapter
        listening = isHere ? sentence?.utf16Range : nil
        listeningIsPaused = isHere && sentence?.isActive == false
        self.mark = mark
        self.selection = selection
    }

    init() {}

    /// The marks as a page or a slice showing `shown` (a range of its chapter's text) draws
    /// them: each cut to it, none where it falls outside. A sentence read aloud on another
    /// page of the chapter is no mark here, so the pages it is not on compare equal as it
    /// moves on, and are not drawn again.
    func clipped(to shown: Range<Int>) -> PageMarks {
        var marks = PageMarks()
        marks.listening = listening.flatMap { Self.clip($0, to: shown) }
        marks.listeningIsPaused = marks.listening != nil && listeningIsPaused
        marks.mark = mark.flatMap { Self.clip($0, to: shown) }
        marks.selection = selection.flatMap { Self.clip($0, to: shown) }
        return marks
    }

    private static func clip(_ range: Range<Int>, to shown: Range<Int>) -> Range<Int>? {
        range.overlaps(shown) ? range.clamped(to: shown) : nil
    }

    /// The marks in the theme's colors: the listening sentence under a search hit, both
    /// under a selection; the listening sentence underlined too where color alone is not
    /// enough (`ReaderMarkColors.underlinesListening(in:)`).
    func highlights(_ colors: ReaderMarkColors, underlinesListening: Bool) -> [PageHighlight] {
        var highlights: [PageHighlight] = []
        if let listening {
            let underline = underlinesListening ? colors.underline.cgColor : nil
            let color = listeningIsPaused ? colors.pausedListening : colors.listening
            highlights.append(PageHighlight(range: listening, color: color.cgColor, underline: underline))
        }
        if let mark { highlights.append(PageHighlight(range: mark, color: colors.search.cgColor)) }
        if let selection { highlights.append(PageHighlight(range: selection, color: colors.selection.cgColor)) }
        return highlights
    }
}
