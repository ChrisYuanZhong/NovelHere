/// How one chapter's STORED text (what the importer wrote: the text every persisted position,
/// bookmark, download and audio piece points into) relates to its SHOWN text (the stored text
/// with the book's text replacements applied, decision 121). Offsets are UTF-16 units.
///
/// The map is a list of edits. Each replaces a non-empty stretch of the stored text with a
/// stretch of the shown text, which may be empty (a deletion); there is no pure insertion.
/// Stored ranges are disjoint and strictly increasing, shown ranges follow in the same order.
/// Text outside every edit is the same on both sides, only moved.
///
/// Two rules turn an offset of one side into an offset of the other:
///
/// - The POINT rule, for a place and for the start of a range: an offset inside an edit moves
///   to the start of the edit's other side, so a place in deleted text moves to the first kept
///   character after it, and a place in replaced text to the start of its replacement.
/// - The END rule, for the exclusive end of a range: an end inside an edit, or at its end,
///   moves to the end of the edit's other side, and never past an edit that starts at it.
///
/// Both are monotone and clamp their input to the text. A range converted with the point rule
/// for its start and the end rule for its end is never inverted, and covers the whole edit it
/// touches.
public struct OffsetMap: Sendable, Equatable {
    /// One replaced stretch: `stored` (never empty) became `shown` (empty for a deletion).
    public struct Edit: Sendable, Equatable {
        public let stored: Range<Int>
        public let shown: Range<Int>

        public init(stored: Range<Int>, shown: Range<Int>) {
            self.stored = stored
            self.shown = shown
        }
    }

    public let edits: [Edit]
    public let storedLength: Int
    public let shownLength: Int

    /// The map of a text nothing was replaced in.
    public static func identity(length: Int) -> OffsetMap {
        OffsetMap(edits: [], storedLength: max(length, 0), shownLength: max(length, 0))
    }

    /// The map of a stored text of `storedLength` units in which each stretch `stored` was
    /// replaced by `shownLength` units, in text order. The stretches must be non-empty, inside
    /// the text, and not overlap (they may abut); anything else is a programming error.
    public init(replacing replacements: [(stored: Range<Int>, shownLength: Int)], storedLength: Int) {
        var edits: [Edit] = []
        edits.reserveCapacity(replacements.count)
        var storedEnd = 0
        var shift = 0
        for replacement in replacements {
            let stored = replacement.stored
            precondition(
                !stored.isEmpty && stored.lowerBound >= storedEnd && stored.upperBound <= storedLength
                    && replacement.shownLength >= 0,
                "OffsetMap edits must be non-empty, in order, disjoint and inside the text")
            let shownStart = stored.lowerBound + shift
            edits.append(Edit(stored: stored, shown: shownStart..<shownStart + replacement.shownLength))
            shift += replacement.shownLength - stored.count
            storedEnd = stored.upperBound
        }
        self.init(edits: edits, storedLength: storedLength, shownLength: storedLength + shift)
    }

    private init(edits: [Edit], storedLength: Int, shownLength: Int) {
        self.edits = edits
        self.storedLength = storedLength
        self.shownLength = shownLength
    }

    public var isIdentity: Bool { edits.isEmpty }

    // MARK: - Offsets

    /// Where a stored place is in the shown text (the point rule).
    public func shown(fromStored offset: Int) -> Int {
        let offset = min(max(offset, 0), storedLength)
        guard let edit = lastEdit(where: { $0.stored.lowerBound <= offset }) else { return offset }
        return offset < edit.stored.upperBound ? edit.shown.lowerBound : edit.shown.upperBound + (offset - edit.stored.upperBound)
    }

    /// Where the exclusive end of a stored range is in the shown text (the end rule).
    public func shownEnd(fromStored end: Int) -> Int {
        let end = min(max(end, 0), storedLength)
        guard let edit = lastEdit(where: { $0.stored.lowerBound < end }) else { return end }
        return end <= edit.stored.upperBound ? edit.shown.upperBound : edit.shown.upperBound + (end - edit.stored.upperBound)
    }

    /// Where a shown place is in the stored text (the point rule). A place where text was
    /// deleted is the first kept character after the deletion.
    public func stored(fromShown offset: Int) -> Int {
        let offset = min(max(offset, 0), shownLength)
        guard let edit = lastEdit(where: { $0.shown.lowerBound <= offset }) else { return offset }
        return offset < edit.shown.upperBound ? edit.stored.lowerBound : edit.stored.upperBound + (offset - edit.shown.upperBound)
    }

    /// Where the exclusive end of a shown range is in the stored text (the end rule). An end
    /// where text was deleted stays before the deletion.
    public func storedEnd(fromShown end: Int) -> Int {
        let end = min(max(end, 0), shownLength)
        guard let edit = lastEdit(where: { $0.shown.lowerBound < end }) else { return end }
        return end <= edit.shown.upperBound ? edit.stored.upperBound : edit.stored.upperBound + (end - edit.shown.upperBound)
    }

    // MARK: - Ranges

    /// The shown text of a stored range: its start by the point rule, its end by the end rule.
    /// Empty (at the start) when the end would come first, which only an empty range, or one
    /// wholly inside deleted text, gives.
    public func shown(fromStored range: Range<Int>) -> Range<Int> {
        let lower = shown(fromStored: range.lowerBound)
        return lower..<max(lower, shownEnd(fromStored: range.upperBound))
    }

    /// The stored text of a shown range: its start by the point rule, its end by the end rule.
    /// A non-empty shown range gives a non-empty stored range that covers every edit it
    /// touches; ranges of neighbors inside one edit therefore overlap.
    public func stored(fromShown range: Range<Int>) -> Range<Int> {
        let lower = stored(fromShown: range.lowerBound)
        return lower..<max(lower, storedEnd(fromShown: range.upperBound))
    }

    /// The last edit `startsBefore` holds for; it holds for a prefix of the edits (starts are
    /// non-decreasing on both sides).
    private func lastEdit(where startsBefore: (Edit) -> Bool) -> Edit? {
        var low = 0
        var high = edits.count
        while low < high {
            let middle = low + (high - low) / 2
            if startsBefore(edits[middle]) { low = middle + 1 } else { high = middle }
        }
        return low > 0 ? edits[low - 1] : nil
    }
}

/// A chapter as the reader shows it and the voices read it (decision 121): the stored chapter
/// with the book's text replacements applied, and the map back to the stored text.
public struct ShownChapter: Sendable, Equatable {
    public var content: ChapterContent
    public var offsets: OffsetMap

    public init(content: ChapterContent, offsets: OffsetMap) {
        self.content = content
        self.offsets = offsets
    }

    /// A chapter no text replacement applies to: the stored content itself.
    public init(stored content: ChapterContent) {
        self.content = content
        self.offsets = .identity(length: content.text.utf16.count)
    }
}
