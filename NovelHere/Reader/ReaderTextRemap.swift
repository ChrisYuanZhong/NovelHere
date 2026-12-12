import CoreModel
import Foundation

/// The reader's side of the stored/shown boundary (decision 121, the coordinate rule). What the
/// page lays out, highlights and searches is the SHOWN text (the book's text replacements
/// applied); every place the reader saves or hands to the facade and the coordinator (the
/// reading position, a bookmark, a seek, the reading place, Stop's place), and every place
/// they hand to it, is in the STORED text, which no replacement moves. The reader converts
/// with the map of the chapter it displays (`ReaderChapter.map`), never with a map read later:
/// the library's text may already be another.
///
/// Pure: offsets and maps only.
nonisolated enum ReaderTextRemap {
    /// A place of the shown text in the stored text (the point rule: a place inside replaced
    /// text is its start). With no map (the chapter's text is not known) the offset stays.
    static func stored(_ shown: TextPosition, in map: OffsetMap?) -> TextPosition {
        guard let map else { return shown }
        return TextPosition(chapterIndex: shown.chapterIndex, utf16Offset: map.stored(fromShown: shown.utf16Offset))
    }

    /// A stored place in the shown text, on a character of it: a place past the end of a
    /// text that became shorter is its last character (the scrolling text shows the line
    /// that holds a place, and no line holds the end).
    static func shown(_ stored: TextPosition, in map: OffsetMap) -> TextPosition {
        let offset = min(map.shown(fromStored: stored.utf16Offset), max(map.shownLength - 1, 0))
        return TextPosition(chapterIndex: stored.chapterIndex, utf16Offset: offset)
    }

    /// The reader's place across a change of the book's text: from the text shown until now
    /// (`old`, the displayed chapter's map) through the stored text into the new one. An edit
    /// elsewhere in the chapter moves the offset and not the place.
    static func place(_ shown: TextPosition, from old: OffsetMap?, to new: OffsetMap) -> TextPosition {
        self.shown(stored(shown, in: old), in: new)
    }

    /// The reader's place now, in the stored text.
    /// - Parameters:
    ///   - live: the surface's place (`ReaderSurface.place`), in whatever text it shows; nil
    ///     with no surface or no text.
    ///   - known: the last place the reader knows in both texts: where it sent the surface
    ///     (the book's opening, a jump, the place after a change of the text), or where the
    ///     text last came to rest.
    ///   - map: the map of the chapter the surface displays `live` in.
    ///
    /// A surface still at the place it was sent to has that place's stored twin, whatever
    /// chapter it still displays (the old text stays on screen until the new one is laid
    /// out); one that moved on its own reports a place of the chapter it displays, converted
    /// with that chapter's map. With neither, the known place stands.
    static func storedPlace(
        live: TextPosition?, known: (shown: TextPosition, stored: TextPosition)?, map: OffsetMap?
    ) -> TextPosition? {
        guard let live else { return known?.stored }
        if let known, known.shown == live { return known.stored }
        if let map { return stored(live, in: map) }
        return known?.stored
    }

    /// The stored text a screen of shown text covers (its first to its last character): what a
    /// bookmark, which is a stored place, is compared with. It covers every replacement the
    /// screen touches whole, so a bookmark made on a page that begins inside replaced text
    /// (stored at the replacement's start) is found on that page again.
    ///
    /// Deleted text is on no screen, yet a bookmark inside it is shown by the screen that
    /// begins with the first character kept after it (the point rule), so that screen covers
    /// it too (decision 121): text deleted right before the screen's first character belongs
    /// to this screen and not to the one that ends before it, and text deleted after the
    /// chapter's last character belongs to the screen that shows the chapter's end. Each
    /// deleted stretch is so on exactly one page, and a chapter deleted whole is covered whole.
    static func storedSpan(of visible: ClosedRange<Int>, in map: OffsetMap) -> ClosedRange<Int> {
        // The end rule stays before a deletion at the offset, the point rule goes past it.
        let lower = min(map.stored(fromShown: visible.lowerBound), map.storedEnd(fromShown: visible.lowerBound))
        let end = visible.upperBound + 1 >= map.shownLength ? map.storedLength : map.storedEnd(fromShown: visible.upperBound + 1)
        return lower...max(lower, end - 1)
    }
}

/// Whether what was made from the book's shown text (the in-book search's hits, which are
/// shown offsets) is still of the text the reader shows (decision 121). Pure.
nonisolated struct TextVersionMark: Equatable {
    /// The reader's `textVersion` the results were made under; nil while there are none.
    private(set) var made: Int?
    /// The reader's text changed since: the results' offsets are another text's.
    private(set) var isStale = false

    /// Results are being made now, under the reader's `version`.
    mutating func made(under version: Int) {
        made = version
        isStale = false
    }

    /// Nothing is held any more.
    mutating func cleared() {
        made = nil
        isStale = false
    }

    /// The reader's text is at `version`: results made under another are stale.
    mutating func textChanged(to version: Int) {
        if let made, made != version { isStale = true }
    }
}
