import CoreModel
import Foundation

/// Applies a book's text replacements (the "显示 + 朗读" rules, decision 121) to one stored
/// chapter, giving the chapter as it is shown and read aloud together with the map back to
/// the stored text. The stored text itself never changes: positions, bookmarks, downloads
/// and audio pieces keep pointing into it, and `OffsetMap` converts.
///
/// - The rules run one after another over the WHOLE chapter text, each on what the rule
///   before it left. A match may therefore span paragraphs (a multi-line block removed by one
///   regex) and may hold pictures, which go with it. A match cannot cross a chapter.
/// - A literal pattern is compared unit by unit, case-sensitive. A regex is an
///   `NSRegularExpression` in which `^` and `$` stand for the start and end of each line;
///   `.` does not cross lines unless the pattern says so (`(?s)`, `[\s\S]`). Matches are
///   taken left to right without overlap, and a match of no text is skipped.
/// - An empty replacement deletes; a replacement of spaces is written as typed. Whatever a
///   rule writes is brought to the form of the stored text first (`written`).
/// - Each match becomes the smallest edits that make it (`CompiledRule.matches`): the text a
///   match keeps (a capture its template writes back, what its replacement begins or ends
///   with in common with it) is not part of an edit, so a place in it stays that place.
/// - Afterwards the spacing the rules left is put right, next to their edits only
///   (`strandedSpaces`): spaces an edit left at the start or end of a paragraph go, and a
///   run of spaces an edit made becomes one space, so a block taken out from between two
///   words, or replaced by a space, leaves exactly one space there. Paragraphs left blank
///   are removed with their line break (`blankParagraphs`). Of the form `TextNormalizer`
///   gives the stored text, the shown text therefore keeps this much: no blank paragraph
///   and no line break at either end, always; and no space at a paragraph's start or end
///   and no run of spaces where the stored text had none. Text no rule touched is never
///   altered: a stored text that is not in that form keeps its own spacing away from the
///   edits. A chapter may be left with no text at all.
///
/// Pure and deterministic, except that a regex may be given a time budget.
public struct TextReplacer: Sendable {
    private let rules: [CompiledRule]

    /// Keeps the enabled, valid "显示 + 朗读" rules that are global or belong to `bookID`, in
    /// the given order.
    public init(rules: [ReplacementRule], bookID: String?) {
        self.rules = rules
            .filter { $0.isEnabled && $0.scope == .displayAndTTS && ($0.bookID == nil || $0.bookID == bookID) }
            .compactMap(CompiledRule.init)
    }

    /// True when no rule applies: every chapter is shown as stored.
    public var isEmpty: Bool { rules.isEmpty }

    /// The rules applied, in order.
    public var ruleIDs: [UUID] { rules.map(\.id) }

    /// The shown chapter of `stored`.
    ///
    /// - `skipping`: rules left out (those the library found too slow for this book).
    /// - `budget`: the time each regex rule may spend matching in this chapter, counted as
    ///   the time the rule itself runs (`MatchingBudget`), so that a suspended app or a
    ///   thread kept waiting costs a rule nothing; nil is no limit. A rule that runs out
    ///   changes nothing in the chapter and is returned in `stalled`; the other rules still
    ///   apply.
    ///
    /// When nothing matches, the result is `stored` itself with an identity map.
    ///
    /// Style runs follow their text: both bounds move by the map's point rule, so runs that
    /// abut still abut, a run that ends inside replaced text ends before the replacement, and
    /// a run wholly inside replaced or deleted text goes; a run over text a match keeps stays.
    /// A picture inside a match goes with it, also from a capture the template writes back.
    /// The title is not replaced.
    ///
    /// Runs to its end whatever happens to the task: a chapter is made for everyone who
    /// asks for it. `applyUnlessCancelled` is for work only its caller waits for.
    public func apply(
        to stored: ChapterContent, skipping: Set<UUID> = [], budget: Duration? = nil
    ) -> (chapter: ShownChapter, stalled: Set<UUID>) {
        do {
            return try apply(to: stored, skipping: skipping, limit: MatchingLimit(budget: budget))
        } catch {
            // Not reached: without `stopsWhenCancelled` nothing is given up.
            return (ShownChapter(stored: stored), [])
        }
    }

    /// `apply`, given up when the current task is canceled (decision 121): between two
    /// rules, and inside a regex rule wherever its budget is checked. For the rule editor's
    /// count, whose question is dropped whenever the user types on.
    public func applyUnlessCancelled(
        to stored: ChapterContent, skipping: Set<UUID> = [], budget: Duration? = nil
    ) throws(CancellationError) -> (chapter: ShownChapter, stalled: Set<UUID>) {
        try apply(to: stored, skipping: skipping, limit: MatchingLimit(budget: budget, stopsWhenCancelled: true))
    }

    private func apply(
        to stored: ChapterContent, skipping: Set<UUID>, limit: MatchingLimit
    ) throws(CancellationError) -> (chapter: ShownChapter, stalled: Set<UUID>) {
        let storedUnits = Array(stored.text.utf16)
        var splice = Splice(units: storedUnits)
        var stalled: Set<UUID> = []
        for rule in rules where !skipping.contains(rule.id) {
            // A literal rule is not timed and so never asks: asked here, once per rule.
            if limit.stopsWhenCancelled, Task.isCancelled { throw CancellationError() }
            let result = rule.matches(in: splice.units, limit: limit)
            guard let matches = result.matches else {
                if result.end == .cancelled { throw CancellationError() }
                stalled.insert(rule.id)
                continue
            }
            // Only what a match changes: one that writes its own text gives nothing here.
            splice.replace(matches)
        }
        guard splice.hasReplacements else { return (ShownChapter(stored: stored), stalled) }
        // Spaces first: the blank paragraphs are judged by what is left of each paragraph.
        splice.replace(
            Self.strandedSpaces(in: splice.units, edits: splice.replacedRanges)
                .map { CompiledRule.Match(range: $0, replacement: []) })
        splice.replace(Self.blankParagraphs(in: splice.units).map { CompiledRule.Match(range: $0, replacement: []) })

        let offsets = OffsetMap(
            replacing: splice.segments.filter(\.isReplaced).map { ($0.stored, $0.shownLength) },
            storedLength: storedUnits.count)
        var content = stored
        content.text = String(decoding: splice.units, as: UTF16.self)
        content.styleRuns = stored.styleRuns.compactMap { run in
            let lower = offsets.shown(fromStored: run.range.lowerBound)
            let upper = offsets.shown(fromStored: run.range.upperBound)
            return lower < upper ? ChapterContent.StyleRun(range: lower..<upper, kind: run.kind) : nil
        }
        content.attachments = stored.attachments.compactMap { attachment in
            guard !offsets.isInsideEdit(stored: attachment.utf16Offset) else { return nil }
            var moved = attachment
            moved.utf16Offset = offsets.shown(fromStored: attachment.utf16Offset)
            return moved
        }
        return (ShownChapter(content: content, offsets: offsets), stalled)
    }

    /// How many times `rule` matches in `text`, as `apply` counts matches for a text rule
    /// (whole text, `^` and `$` per line, matches of no text left out); for the rule editor's
    /// "N matches in this chapter". A pronunciation rule is counted over the whole text with
    /// its own options, which is close to, not exactly, what it replaces sentence by sentence
    /// in the TTS text. Whether the rule is enabled does not matter. 0 for a rule that fails
    /// validation; nil when a regex had run for `budget` and was still matching (see `apply`
    /// for how that time is counted).
    public static func matchCount(of rule: ReplacementRule, in text: String, budget: Duration? = nil) -> Int? {
        guard let compiled = CompiledRule(rule) else { return 0 }
        return compiled.matchCount(in: Array(text.utf16), limit: MatchingLimit(budget: budget)).count
    }

    /// `matchCount`, given up when the current task is canceled (decision 121; see
    /// `applyUnlessCancelled`).
    public static func matchCountUnlessCancelled(
        of rule: ReplacementRule, in text: String, budget: Duration? = nil
    ) throws(CancellationError) -> Int? {
        guard let compiled = CompiledRule(rule) else { return 0 }
        if Task.isCancelled { throw CancellationError() }
        let result = compiled.matchCount(
            in: Array(text.utf16), limit: MatchingLimit(budget: budget, stopsWhenCancelled: true))
        if result.end == .cancelled { throw CancellationError() }
        return result.count
    }

    // MARK: - What a rule writes

    /// A replacement as it goes into the shown text: NFC as the stored text is, without the
    /// picture placeholder (a picture cannot be written, only kept) and without line
    /// separators other than "\n", which a regex template can bring back from a capture and
    /// which then separates paragraphs as it did.
    static func written(_ replacement: String) -> [UInt16] {
        replacement.precomposedStringWithCanonicalMapping.utf16.filter { unit in
            switch unit {
            case 0xFFFC, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029: false
            default: true
            }
        }
    }

    // MARK: - Spaces left by edits

    /// What to delete so that the rules leave the spacing of `units` as `TextNormalizer`
    /// would (decision 121): of every run of spaces that is the rules' doing, all of it when
    /// it stands at the start or end of a paragraph, else all but its first space. `edits`
    /// are the stretches of `units` the rules wrote, in order (empty for a deletion).
    ///
    /// A run is the rules' doing when an edit wrote part of it, or brought it together: a
    /// deletion inside it joined its halves, or an edit removed what stood between it and
    /// the paragraph's edge (or wrote the line break that now is that edge). A run that
    /// merely stands beside an edit is as the stored text had it and is left alone, as is
    /// every run away from the edits, which is not even looked at. A paragraph that is only
    /// spaces is left to `blankParagraphs`.
    static func strandedSpaces(in units: [UInt16], edits: [Range<Int>]) -> [Range<Int>] {
        // The runs of spaces that touch an edit, each once, in order.
        var runs: [Range<Int>] = []
        for edit in edits {
            var index = edit.lowerBound
            if let last = runs.last, last.upperBound >= index {
                index = last.upperBound
            } else {
                while index > 0, isSpace(units[index - 1]) { index -= 1 }
            }
            while index <= edit.upperBound, index < units.count {
                guard isSpace(units[index]) else {
                    index += 1
                    continue
                }
                var end = index + 1
                while end < units.count, isSpace(units[end]) { end += 1 }
                runs.append(index..<end)
                index = end
            }
        }

        var deletions: [Range<Int>] = []
        var first = 0
        for run in runs {
            let atStart = run.lowerBound == 0 || units[run.lowerBound - 1] == 0x0A
            let atEnd = run.upperBound == units.count || units[run.upperBound] == 0x0A
            guard atStart != atEnd || (!atStart && run.count > 1) else { continue }
            while first < edits.count, edits[first].upperBound < run.lowerBound { first += 1 }
            var index = first
            while index < edits.count, edits[index].lowerBound <= run.upperBound {
                let edit = edits[index]
                // At a paragraph's start an edit that ends where the run begins counts (it
                // took away, or wrote, what is before the run); at its end one that begins
                // where the run ends; inside a paragraph only an edit in the run itself.
                if edit.lowerBound < run.upperBound || (atEnd && edit.lowerBound == run.upperBound),
                   edit.upperBound > run.lowerBound || (atStart && edit.upperBound == run.lowerBound) {
                    deletions.append(atStart || atEnd ? run : run.lowerBound + 1..<run.upperBound)
                    break
                }
                index += 1
            }
        }
        return deletions
    }

    // MARK: - Blank paragraphs

    /// What to delete so that no paragraph of `units` is blank (empty, or only the spaces
    /// `TextNormalizer` collapses): each run of blank paragraphs up to the start of the next
    /// paragraph, and a run at the end together with the line break before it.
    static func blankParagraphs(in units: [UInt16]) -> [Range<Int>] {
        var deletions: [Range<Int>] = []
        var runStart: Int?
        var start = 0
        for index in 0...units.count where index == units.count || units[index] == 0x0A {
            if units[start..<index].allSatisfy(isSpace) {
                if runStart == nil { runStart = start }
            } else if let run = runStart {
                deletions.append(run..<start)
                runStart = nil
            }
            start = index + 1
        }
        if let run = runStart {
            let lower = max(run - 1, 0)
            if lower < units.count { deletions.append(lower..<units.count) }
        }
        return deletions
    }

    /// The horizontal whitespace `TextNormalizer` collapses.
    private static func isSpace(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x09, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x202F, 0x205F, 0x3000: true
        default: false
        }
    }
}

extension OffsetMap {
    /// True when the stored unit at `offset` was replaced or deleted.
    fileprivate func isInsideEdit(stored offset: Int) -> Bool {
        var low = 0
        var high = edits.count
        while low < high {
            let middle = low + (high - low) / 2
            if edits[middle].stored.upperBound <= offset { low = middle + 1 } else { high = middle }
        }
        return low < edits.count && edits[low].stored.lowerBound <= offset
    }
}

/// A chapter's text while rules are applied to it: the units as they stand, and which stored
/// stretch each part of them came from.
private struct Splice {
    /// A stretch of the stored text and what stands for it now: itself (`isReplaced` false,
    /// `shownLength` its own length) or `shownLength` units written by rules. The segments
    /// cover the stored text and the current units, both in order, without gaps. A replaced
    /// segment's stored stretch is never empty.
    struct Segment {
        var stored: Range<Int>
        var shownLength: Int
        var isReplaced: Bool
    }

    private(set) var units: [UInt16]
    private(set) var segments: [Segment]
    private(set) var hasReplacements = false

    /// Where the replaced segments stand in `units`, in order: the stretches the rules
    /// wrote, empty for a deletion.
    var replacedRanges: [Range<Int>] {
        var ranges: [Range<Int>] = []
        var position = 0
        for segment in segments {
            if segment.isReplaced { ranges.append(position..<position + segment.shownLength) }
            position += segment.shownLength
        }
        return ranges
    }

    init(units: [UInt16]) {
        self.units = units
        segments = units.isEmpty ? [] : [Segment(stored: 0..<units.count, shownLength: units.count, isReplaced: false)]
    }

    /// Replaces `matches` (non-empty ranges of `units`, in order, not overlapping).
    ///
    /// A match cuts the kept segments at its bounds. A replaced segment it touches is taken
    /// in whole, since nothing says which of its stored units a part of its replacement
    /// stands for: the new segment's stored stretch is the union, and its text is what the
    /// matches left of the segments taken, with each match's replacement in its place.
    /// Several matches inside one replaced segment therefore end up in one new segment.
    /// Replaced segments that only abut stay apart, so a place in the second is not thrown
    /// back to the first.
    mutating func replace(_ matches: [CompiledRule.Match]) {
        guard !matches.isEmpty else { return }
        let units = units
        let segments = segments
        var newUnits: [UInt16] = []
        newUnits.reserveCapacity(units.count)
        var newSegments: [Segment] = []
        newSegments.reserveCapacity(segments.count + 2 * matches.count)
        // `current` is what is left of segment `index`; it starts at `position` in `units`.
        var index = 0
        var current = segments.first
        var position = 0
        func next() -> Segment? {
            index += 1
            return index < segments.count ? segments[index] : nil
        }
        /// The replaced segment being built: the stored stretch taken so far, where its text
        /// starts in `newUnits`, and how far `units` has been written into it. What it has
        /// taken of `units` ends at `position`.
        var open: (storedLower: Int, storedUpper: Int, start: Int, written: Int)?
        func close() {
            guard let segment = open else { return }
            newUnits.append(contentsOf: units[segment.written..<position])
            newSegments.append(Segment(
                stored: segment.storedLower..<segment.storedUpper, shownLength: newUnits.count - segment.start,
                isReplaced: true))
            open = nil
        }

        for match in matches {
            if let segment = open, match.range.lowerBound < position {
                // Inside a replaced segment an earlier match already took.
                newUnits.append(contentsOf: units[segment.written..<match.range.lowerBound])
            } else {
                close()
                // Segments that end at or before the match, deletions at its start among them.
                while let segment = current, position + segment.shownLength <= match.range.lowerBound {
                    newUnits.append(contentsOf: units[position..<position + segment.shownLength])
                    newSegments.append(segment)
                    position += segment.shownLength
                    current = next()
                }
                guard let segment = current else { break }
                if !segment.isReplaced, match.range.lowerBound > position {
                    // The kept text before the match stays a segment of its own.
                    let kept = match.range.lowerBound - position
                    newUnits.append(contentsOf: units[position..<match.range.lowerBound])
                    newSegments.append(Segment(
                        stored: segment.stored.lowerBound..<segment.stored.lowerBound + kept, shownLength: kept,
                        isReplaced: false))
                    current = Segment(
                        stored: segment.stored.lowerBound + kept..<segment.stored.upperBound,
                        shownLength: segment.shownLength - kept, isReplaced: false)
                    position = match.range.lowerBound
                }
                let storedLower = current?.stored.lowerBound ?? segment.stored.lowerBound
                open = (storedLower, storedLower, newUnits.count, position)
                // A replaced segment's text before the match stays, inside the new segment.
                newUnits.append(contentsOf: units[position..<match.range.lowerBound])
            }
            newUnits.append(contentsOf: match.replacement)

            // Take segments up to the match's end: those wholly inside it (deletions among
            // them), then the one it ends in, whole if it is a replaced one.
            if match.range.upperBound > position, var segment = current {
                while position + segment.shownLength < match.range.upperBound, let following = next() {
                    position += segment.shownLength
                    segment = following
                }
                let taken = match.range.upperBound - position
                if segment.isReplaced || taken >= segment.shownLength {
                    open?.storedUpper = segment.stored.upperBound
                    position += segment.shownLength
                    current = next()
                } else {
                    open?.storedUpper = segment.stored.lowerBound + taken
                    current = Segment(
                        stored: segment.stored.lowerBound + taken..<segment.stored.upperBound,
                        shownLength: segment.shownLength - taken, isReplaced: false)
                    position = match.range.upperBound
                }
            }
            open?.written = match.range.upperBound
        }
        close()
        while let segment = current {
            newUnits.append(contentsOf: units[position..<position + segment.shownLength])
            newSegments.append(segment)
            position += segment.shownLength
            current = next()
        }
        self.units = newUnits
        self.segments = newSegments
        hasReplacements = true
    }
}
