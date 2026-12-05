import CoreModel
import Foundation

public enum SeekUnit: String, Codable, Sendable, CaseIterable {
    case sentence, paragraph, character, word, second, minute, chapter
}

public enum SeekDirection: String, Codable, Sendable, CaseIterable {
    case backward, forward
}

public struct SeekRequest: Codable, Sendable, Hashable {
    /// A negative amount reverses `direction`; 0 means "start of the current sentence".
    public var amount: Int
    public var unit: SeekUnit
    public var direction: SeekDirection

    public init(amount: Int, unit: SeekUnit, direction: SeekDirection) {
        self.amount = amount
        self.unit = unit
        self.direction = direction
    }
}

/// What seek conversion needs to know about a book. Chapters are loaded only as far as a
/// seek reaches.
public protocol SeekTextSource {
    var chapterCount: Int { get }
    /// The chapter's sentences in order (empty for a chapter without text).
    func sentences(inChapter chapterIndex: Int) -> [Sentence]
    /// The chapter's display text. Only asked for the `word` unit.
    func text(ofChapter chapterIndex: Int) -> String
    /// Listening seconds of a sentence when stored audio says so (audio is made at the speed) (0 for a skipped sentence),
    /// or nil to estimate from its length.
    func audioDuration(ofSentence sentenceIndex: Int, inChapter chapterIndex: Int) -> TimeInterval?
}

extension SeekTextSource {
    public func audioDuration(ofSentence sentenceIndex: Int, inChapter chapterIndex: Int) -> TimeInterval? { nil }
}

public struct SeekResult: Sendable, Hashable {
    public enum Boundary: Sendable, Hashable {
        case bookStart, bookEnd
    }

    /// Always the start of a sentence (or offset 0 of a chapter without text).
    public var position: TextPosition
    /// Set when the request reached past the start or end of the book and was cut short.
    public var boundary: Boundary?

    public init(position: TextPosition, boundary: Boundary? = nil) {
        self.position = position
        self.boundary = boundary
    }
}

/// Converts seek requests into target sentence starts (PLAN 6.11). Pure.
///
/// Rules shared by all units:
/// - The result is a sentence start. A seek with a positive amount always moves when it can:
///   forward lands after the current sentence, backward lands before the current position.
/// - When the book ends first, the seek goes as far as whole units exist and sets `boundary`.
///   A forward seek that cannot move at all stays at the start of the current sentence.
///
/// Units:
/// - `sentence`, `paragraph`, `chapter`: index arithmetic on the unit containing the position
///   (backward 1 = the previous sentence / paragraph / chapter start, wherever the position is
///   inside the current one). Short sentences and paragraphs go with the one before them
///   (`shortUnits`, decision 92): a step neither lands on nor counts them, and "the start of
///   the current sentence" (amount 0) is the start of the sentence a short one goes with.
/// - `character`: UTF-16 units of display text; lands on the start of the containing sentence.
/// - `word`: each CJK character is a word, as is each whitespace-delimited run of other
///   characters; lands on the start of the sentence containing the n-th word.
/// - `second`, `minute`: listening time (design-2 §1.7: the speed is synthesized, so stored
///   audio already lasts as long as it is heard), measured with stored sentence durations
///   where the source has them and `secondsPerCharacter` otherwise; lands on the nearest
///   sentence start. The amount is the step of its unit (`SkipStep.amount(in:)`: each
///   unit keeps its own).
public struct SeekUnits: Sendable, Hashable {
    /// The listening speed, 1 = normal. Only the default pace depends on it.
    public var speed: Double
    /// Listening seconds per character of text with no stored audio: by default the 1x seed
    /// divided by the speed.
    public var secondsPerCharacter: Double
    /// Which sentences and paragraphs are too short to count (decision 92); off by default.
    public var shortUnits: ShortUnitSkipping

    /// `secondsPerCharacter` nil (or not positive): the default pace at `speed`.
    public init(speed: Double = 1, secondsPerCharacter: Double? = nil, shortUnits: ShortUnitSkipping = .off) {
        self.shortUnits = shortUnits
        let speed = speed.isFinite && speed > 0 ? speed : 1
        self.speed = speed
        let pace = BufferPolicy.defaultSecondsPerCharacter / speed
        self.secondsPerCharacter = secondsPerCharacter.map { $0.isFinite && $0 > 0 ? $0 : pace } ?? pace
    }

    public func target(
        for request: SeekRequest,
        from position: TextPosition,
        in source: some SeekTextSource
    ) -> SeekResult {
        let chapterCount = source.chapterCount
        guard chapterCount > 0 else { return SeekResult(position: TextPosition(chapterIndex: 0)) }

        var walker = Walker(source: source, chapterCount: chapterCount)
        var forward = request.direction == .forward
        if request.amount < 0 { forward.toggle() }
        let amount = Int(clamping: request.amount.magnitude)

        let chapter = min(max(position.chapterIndex, 0), chapterCount - 1)
        let rawOffset = position.chapterIndex > chapter ? Int.max : (position.chapterIndex < chapter ? 0 : position.utf16Offset)

        if request.unit == .chapter, amount > 0 {
            let wanted = forward ? chapter.addingReportingOverflow(amount) : chapter.subtractingReportingOverflow(amount)
            let target = wanted.overflow ? (forward ? Int.max : Int.min) : wanted.partialValue
            if forward, chapter < chapterCount - 1 {
                return SeekResult(
                    position: walker.chapterStart(min(target, chapterCount - 1)),
                    boundary: target > chapterCount - 1 ? .bookEnd : nil
                )
            }
            if !forward {
                return SeekResult(position: walker.chapterStart(max(target, 0)), boundary: target < 0 ? .bookStart : nil)
            }
            // Forward in the last chapter: stay at the current sentence.
            guard let here = walker.locate(chapter: chapter, offset: rawOffset, preferPrevious: false) else {
                return SeekResult(position: TextPosition(chapterIndex: chapter), boundary: .bookEnd)
            }
            return SeekResult(position: walker.position(here.cursor), boundary: .bookEnd)
        }

        // From a chapter without text, a forward seek starts at the end of the text before it
        // and a backward seek at the start of the text after it, so neither skips a sentence.
        guard let here = walker.locate(chapter: chapter, offset: rawOffset, preferPrevious: forward && amount > 0) else {
            return SeekResult(position: TextPosition(chapterIndex: chapter))   // no sentence in the book
        }
        let current = here.cursor
        let origin = TextPosition(chapterIndex: current.chapter, utf16Offset: here.offset)
        guard amount > 0 else {
            let start = request.unit == .sentence ? countedStart(current, grain: .sentence, walker: &walker) : current
            return SeekResult(position: walker.position(start))
        }

        switch request.unit {
        case .sentence:
            return countedTarget(amount: amount, forward: forward, current: current, grain: .sentence, walker: &walker)

        case .paragraph:
            return countedTarget(amount: amount, forward: forward, current: current, grain: .paragraph, walker: &walker)

        case .chapter:
            var cursor = current
            for _ in 0..<amount {
                guard let next = forward ? walker.next(cursor) : walker.previous(cursor) else {
                    return SeekResult(position: walker.position(cursor), boundary: forward ? .bookEnd : .bookStart)
                }
                cursor = next
            }
            return SeekResult(position: walker.position(cursor))

        case .character:
            let landing = forward
                ? characterLanding(forward: amount, from: origin, walker: &walker)
                : characterLanding(backward: amount, from: origin, walker: &walker)
            return forward
                ? finishForward(landing, current: current, walker: &walker)
                : finishBackward(landing, origin: origin, walker: &walker)

        case .word:
            let landing = wordLanding(amount: amount, forward: forward, from: origin, walker: &walker)
            return forward
                ? finishForward(landing, current: current, walker: &walker)
                : finishBackward(landing, origin: origin, walker: &walker)

        case .second, .minute:
            let audioSeconds = Double(amount) * (request.unit == .minute ? 60 : 1)
            return timeTarget(audioSeconds: audioSeconds, forward: forward, current: current, origin: origin, walker: &walker)
        }
    }

    // MARK: - Sentences and paragraphs

    private enum Grain { case sentence, paragraph }

    /// `amount` sentences or paragraphs from `current`, passing over short ones.
    private func countedTarget<Source>(
        amount: Int, forward: Bool, current: Cursor, grain: Grain, walker: inout Walker<Source>
    ) -> SeekResult {
        var cursor = forward ? current : countedStart(unitStart(current, grain, &walker), grain: grain, walker: &walker)
        for _ in 0..<amount {
            if forward {
                guard var next = nextUnit(cursor, grain, &walker) else {
                    return SeekResult(position: walker.position(cursor), boundary: .bookEnd)
                }
                // Short units after it go with the unit just passed.
                var passed: TimeInterval = 0
                while next.index > 0, let length = shortLength(next, grain, &walker), passed + length <= shortUnits.limit,
                      let after = nextUnit(next, grain, &walker) {
                    passed += length
                    next = after
                }
                cursor = next
            } else {
                guard let previous = walker.previous(cursor) else {
                    return SeekResult(position: walker.position(cursor), boundary: .bookStart)
                }
                cursor = countedStart(unitStart(previous, grain, &walker), grain: grain, walker: &walker)
            }
        }
        return SeekResult(position: walker.position(cursor))
    }

    /// The start of the unit that counts for the unit starting at `start`: the unit itself,
    /// or for a short one the unit before it that a run of short units goes with, as far as
    /// `shortUnits.limit` allows and never before the chapter's first unit.
    private func countedStart<Source>(_ start: Cursor, grain: Grain, walker: inout Walker<Source>) -> Cursor {
        var cursor = start
        var passed: TimeInterval = 0
        while cursor.index > 0, let length = shortLength(cursor, grain, &walker), passed + length <= shortUnits.limit {
            passed += length
            cursor = unitStart(Cursor(chapter: cursor.chapter, index: cursor.index - 1), grain, &walker)
        }
        return cursor
    }

    private func unitStart<Source>(_ cursor: Cursor, _ grain: Grain, _ walker: inout Walker<Source>) -> Cursor {
        grain == .sentence ? cursor : walker.paragraphStart(cursor)
    }

    /// The start of the unit after the one holding `cursor`; nil at the book's end. A new
    /// chapter starts a new paragraph.
    private func nextUnit<Source>(_ cursor: Cursor, _ grain: Grain, _ walker: inout Walker<Source>) -> Cursor? {
        guard grain == .paragraph else { return walker.next(cursor) }
        let paragraph = walker.sentence(cursor).paragraphIndex
        var probe = cursor
        repeat {
            guard let next = walker.next(probe) else { return nil }
            probe = next
        } while probe.chapter == cursor.chapter && walker.sentence(probe).paragraphIndex == paragraph
        return probe
    }

    /// The 1× seconds of the unit starting at `start` when it is short; nil when it counts.
    private func shortLength<Source>(_ start: Cursor, _ grain: Grain, _ walker: inout Walker<Source>) -> TimeInterval? {
        guard shortUnits.shorterThan > 0 else { return nil }
        var length = duration(start, &walker) * speed
        if grain == .paragraph {
            let paragraph = walker.sentence(start).paragraphIndex
            var index = start.index + 1
            while index < walker.sentences(start.chapter).count,
                  walker.sentences(start.chapter)[index].paragraphIndex == paragraph,
                  length < shortUnits.shorterThan {
                length += duration(Cursor(chapter: start.chapter, index: index), &walker) * speed
                index += 1
            }
        }
        return length < shortUnits.shorterThan ? length : nil
    }

    /// Listening seconds of a sentence at the speed: stored audio, else estimated from its length.
    private func duration<Source>(_ cursor: Cursor, _ walker: inout Walker<Source>) -> TimeInterval {
        let known = walker.source.audioDuration(ofSentence: cursor.index, inChapter: cursor.chapter)
        return max(known ?? Double(walker.sentence(cursor).range.count) * secondsPerCharacter, 0)
    }

    // MARK: - Characters and words

    /// The sentence containing the character `amount` units after `origin`; nil past the book end.
    private func characterLanding<Source>(
        forward amount: Int, from origin: TextPosition, walker: inout Walker<Source>
    ) -> Cursor? {
        var chapter = origin.chapterIndex
        var offset = origin.utf16Offset
        var remaining = amount
        while true {
            let end = walker.sentences(chapter).last?.range.upperBound ?? offset
            if remaining < end - offset {
                return walker.locate(chapter: chapter, offset: offset + remaining)?.cursor
            }
            remaining -= max(end - offset, 0)
            guard let next = walker.firstCursor(fromChapter: chapter + 1) else { return nil }
            chapter = next.chapter
            offset = walker.sentence(next).range.lowerBound
        }
    }

    /// The sentence containing the character `amount` units before `origin`; nil before the book start.
    private func characterLanding<Source>(
        backward amount: Int, from origin: TextPosition, walker: inout Walker<Source>
    ) -> Cursor? {
        var chapter = origin.chapterIndex
        var offset = origin.utf16Offset
        var remaining = amount
        while true {
            let start = walker.sentences(chapter).first?.range.lowerBound ?? offset
            if remaining <= offset - start {
                return walker.locate(chapter: chapter, offset: offset - remaining)?.cursor
            }
            remaining -= max(offset - start, 0)
            guard let previous = walker.lastCursor(throughChapter: chapter - 1) else { return nil }
            chapter = previous.chapter
            offset = walker.sentence(previous).range.upperBound
        }
    }

    /// The sentence containing the `amount`-th word start after / before `origin`; nil if the
    /// book has fewer.
    private func wordLanding<Source>(
        amount: Int, forward: Bool, from origin: TextPosition, walker: inout Walker<Source>
    ) -> Cursor? {
        var chapter = origin.chapterIndex
        var remaining = amount
        var limit = origin.utf16Offset      // words strictly beyond this offset count
        while chapter >= 0, chapter < walker.chapterCount {
            if !walker.sentences(chapter).isEmpty {
                let starts = Self.wordStarts(in: walker.source.text(ofChapter: chapter))
                    .filter { forward ? $0 > limit : $0 < limit }
                if starts.count >= remaining {
                    let offset = forward ? starts[remaining - 1] : starts[starts.count - remaining]
                    return walker.locate(chapter: chapter, offset: offset)?.cursor
                }
                remaining -= starts.count
            }
            chapter += forward ? 1 : -1
            limit = forward ? -1 : Int.max
        }
        return nil
    }

    /// UTF-16 offsets at which words start: every CJK character (punctuation included, as for
    /// the character unit) and every whitespace-delimited run of other characters.
    static func wordStarts(in text: String) -> [Int] {
        var starts: [Int] = []
        var offset = 0
        var insideRun = false
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if BuiltInTTSRules.isWhitespace(value) || value == 0xFFFC {
                insideRun = false
            } else if isCJK(value) {
                starts.append(offset)
                insideRun = false
            } else if !isExtender(value), !insideRun {
                starts.append(offset)
                insideRun = true
            }
            offset += UTF16.width(scalar)
        }
        return starts
    }

    /// Scripts written without spaces between words, and full-width forms. Hangul is not included.
    private static func isCJK(_ value: UInt32) -> Bool {
        switch value {
        case 0x2E80...0x3098, 0x309B...0x312F, 0x3190...0xA4CF, 0xF900...0xFAFF,
             0xFE30...0xFE4F, 0xFF00...0xFFEF, 0x20000...0x3FFFF:
            true
        default:
            false
        }
    }

    /// Combining marks, kana voicing marks, ZWJ and variation selectors stay with what precedes them.
    private static func isExtender(_ value: UInt32) -> Bool {
        switch value {
        case 0x0300...0x036F, 0x200D, 0x3099, 0x309A, 0xFE00...0xFE0F, 0xE0100...0xE01EF: true
        default: false
        }
    }

    // MARK: - Listening time

    private func timeTarget<Source>(
        audioSeconds: TimeInterval, forward: Bool, current: Cursor, origin: TextPosition, walker: inout Walker<Source>
    ) -> SeekResult {
        let range = walker.sentence(current).range
        let played = range.isEmpty ? 0 : min(max(Double(origin.utf16Offset - range.lowerBound) / Double(range.count), 0), 1)
        let currentDuration = duration(current, &walker)

        if forward {
            guard var candidate = walker.next(current) else {
                return SeekResult(position: walker.position(current), boundary: .bookEnd)
            }
            var startsIn = currentDuration * (1 - played)     // audio until the candidate starts
            while startsIn < audioSeconds {
                let nextStartsIn = startsIn + duration(candidate, &walker)
                guard let next = walker.next(candidate) else {
                    return SeekResult(
                        position: walker.position(candidate),
                        boundary: audioSeconds >= nextStartsIn ? .bookEnd : nil
                    )
                }
                guard nextStartsIn <= audioSeconds
                        || abs(nextStartsIn - audioSeconds) < abs(startsIn - audioSeconds) else { break }
                candidate = next
                startsIn = nextStartsIn
            }
            return SeekResult(position: walker.position(candidate))
        }

        var candidate = current
        var startedAgo = currentDuration * played             // audio since the candidate started
        var boundary: SeekResult.Boundary?
        while startedAgo < audioSeconds {
            guard let previous = walker.previous(candidate) else {
                boundary = .bookStart
                break
            }
            let previousStartedAgo = startedAgo + duration(previous, &walker)
            guard previousStartedAgo <= audioSeconds
                    || abs(previousStartedAgo - audioSeconds) < abs(startedAgo - audioSeconds) else { break }
            candidate = previous
            startedAgo = previousStartedAgo
        }
        var result = finishBackward(candidate, origin: origin, walker: &walker)
        result.boundary = result.boundary ?? boundary
        return result
    }

    // MARK: - Making sure the seek moves

    private func finishForward<Source>(
        _ landing: Cursor?, current: Cursor, walker: inout Walker<Source>
    ) -> SeekResult {
        guard let landing else {
            let last = walker.lastCursor(throughChapter: walker.chapterCount - 1) ?? current
            return SeekResult(position: walker.position(max(last, current)), boundary: .bookEnd)
        }
        if landing > current { return SeekResult(position: walker.position(landing)) }
        guard let next = walker.next(current) else {
            return SeekResult(position: walker.position(current), boundary: .bookEnd)
        }
        return SeekResult(position: walker.position(next))
    }

    private func finishBackward<Source>(
        _ landing: Cursor?, origin: TextPosition, walker: inout Walker<Source>
    ) -> SeekResult {
        guard let landing else {
            let first = walker.firstCursor(fromChapter: 0)
            return SeekResult(position: first.map { walker.position($0) } ?? origin, boundary: .bookStart)
        }
        if walker.position(landing) < origin { return SeekResult(position: walker.position(landing)) }
        guard let previous = walker.previous(landing) else {
            return SeekResult(position: walker.position(landing), boundary: .bookStart)
        }
        return SeekResult(position: walker.position(previous))
    }
}

/// A sentence of the book: chapter index and index in that chapter's sentence list.
private struct Cursor: Comparable {
    var chapter: Int
    var index: Int

    static func < (lhs: Cursor, rhs: Cursor) -> Bool {
        (lhs.chapter, lhs.index) < (rhs.chapter, rhs.index)
    }
}

/// Steps through sentences across chapters, loading one chapter's list at a time.
private struct Walker<Source: SeekTextSource> {
    let source: Source
    let chapterCount: Int
    private var cachedChapter = -1
    private var cached: [Sentence] = []

    init(source: Source, chapterCount: Int) {
        self.source = source
        self.chapterCount = chapterCount
    }

    mutating func sentences(_ chapter: Int) -> [Sentence] {
        if chapter != cachedChapter {
            cached = (0..<chapterCount).contains(chapter) ? source.sentences(inChapter: chapter) : []
            cachedChapter = chapter
        }
        return cached
    }

    mutating func sentence(_ cursor: Cursor) -> Sentence {
        sentences(cursor.chapter)[cursor.index]
    }

    mutating func position(_ cursor: Cursor) -> TextPosition {
        TextPosition(chapterIndex: cursor.chapter, utf16Offset: sentence(cursor).range.lowerBound)
    }

    mutating func chapterStart(_ chapter: Int) -> TextPosition {
        TextPosition(chapterIndex: chapter, utf16Offset: sentences(chapter).first?.range.lowerBound ?? 0)
    }

    /// First sentence of the first chapter at or after `chapter` that has any.
    mutating func firstCursor(fromChapter chapter: Int) -> Cursor? {
        var chapter = max(chapter, 0)
        while chapter < chapterCount {
            if !sentences(chapter).isEmpty { return Cursor(chapter: chapter, index: 0) }
            chapter += 1
        }
        return nil
    }

    /// Last sentence of the last chapter at or before `chapter` that has any.
    mutating func lastCursor(throughChapter chapter: Int) -> Cursor? {
        var chapter = min(chapter, chapterCount - 1)
        while chapter >= 0 {
            let count = sentences(chapter).count
            if count > 0 { return Cursor(chapter: chapter, index: count - 1) }
            chapter -= 1
        }
        return nil
    }

    mutating func next(_ cursor: Cursor) -> Cursor? {
        cursor.index + 1 < sentences(cursor.chapter).count
            ? Cursor(chapter: cursor.chapter, index: cursor.index + 1)
            : firstCursor(fromChapter: cursor.chapter + 1)
    }

    mutating func previous(_ cursor: Cursor) -> Cursor? {
        cursor.index > 0
            ? Cursor(chapter: cursor.chapter, index: cursor.index - 1)
            : lastCursor(throughChapter: cursor.chapter - 1)
    }

    mutating func paragraphStart(_ cursor: Cursor) -> Cursor {
        let list = sentences(cursor.chapter)
        var index = cursor.index
        while index > 0, list[index - 1].paragraphIndex == list[cursor.index].paragraphIndex { index -= 1 }
        return Cursor(chapter: cursor.chapter, index: index)
    }

    /// The sentence containing `offset` (the last one starting at or before it) and the offset
    /// clamped to the chapter's text. For a chapter without sentences: the start of the next
    /// sentence of the book or the end of the previous one, in the preferred order. Nil if the
    /// book has none.
    mutating func locate(chapter: Int, offset: Int, preferPrevious: Bool = false) -> (cursor: Cursor, offset: Int)? {
        let list = sentences(chapter)
        guard !list.isEmpty else {
            let next = firstCursor(fromChapter: chapter + 1)
            let previous = lastCursor(throughChapter: chapter - 1)
            if let previous, preferPrevious || next == nil {
                return (previous, sentence(previous).range.upperBound)
            }
            return next.map { ($0, sentence($0).range.lowerBound) }
        }
        let clamped = min(max(offset, list[0].range.lowerBound), list[list.count - 1].range.upperBound)
        var low = 0
        var high = list.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if list[middle].range.lowerBound <= clamped { low = middle } else { high = middle - 1 }
        }
        return (Cursor(chapter: chapter, index: low), clamped)
    }
}
