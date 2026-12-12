import CoreModel
import Foundation

/// Hash of one sentence's TTS text: the first 16 bytes of SHA-256 over its UTF-8 bytes,
/// as 32 lowercase hex digits. Stored audio stays valid exactly as long as this is unchanged.
public struct SentenceHash: Hashable, Codable, Sendable, CustomStringConvertible {
    public let hex: String

    public init(ttsText: String) {
        hex = String(StableHash.sha256Hex(ttsText).prefix(32))
    }

    /// Nil unless `hex` is 32 lowercase hex digits.
    public init?(hex: String) {
        let isHex = hex.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
        guard hex.utf8.count == 32, isHex else { return nil }
        self.hex = hex
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let hash = SentenceHash(hex: try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a sentence hash")
        }
        self = hash
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(hex)
    }

    public var description: String { hex }
}

/// A user replacement (PLAN 6.10), e.g. for 多音字 and names.
public struct ReplacementRule: Codable, Sendable, Hashable, Identifiable {
    public enum Scope: String, Codable, Sendable, CaseIterable {
        /// "仅朗读": applied to TTS text only.
        case ttsOnly
        /// "显示 + 朗读": applied to the display text, before sentences are split.
        case displayAndTTS
    }

    public enum ValidationError: Error, Equatable, Sendable {
        case emptyPattern
        case invalidRegex
    }

    public var id: UUID
    /// Literal text (matched code point by code point, case-sensitive) or an ICU regular expression.
    public var pattern: String
    /// For a regex rule this is a template: `$1` inserts a capture group.
    public var replacement: String
    public var isRegex: Bool
    public var scope: Scope
    public var isEnabled: Bool
    /// Nil = every book.
    public var bookID: String?

    public init(
        id: UUID = UUID(),
        pattern: String,
        replacement: String,
        isRegex: Bool = false,
        scope: Scope = .ttsOnly,
        isEnabled: Bool = true,
        bookID: String? = nil
    ) {
        self.id = id
        self.pattern = pattern
        self.replacement = replacement
        self.isRegex = isRegex
        self.scope = scope
        self.isEnabled = isEnabled
        self.bookID = bookID
    }

    /// A rule that fails validation is ignored by the pipeline.
    public func validate() throws(ValidationError) {
        if pattern.isEmpty { throw .emptyPattern }
        if isRegex, (try? NSRegularExpression(pattern: pattern, options: regexOptions)) == nil { throw .invalidRegex }
    }

    /// How a regex rule's pattern is compiled. A text rule (decision 121) is matched against
    /// a whole chapter, so `^` and `$` stand for the start and end of each line there; a
    /// pronunciation rule is matched against one sentence, as it always was.
    var regexOptions: NSRegularExpression.Options {
        scope == .displayAndTTS ? [.anchorsMatchLines] : []
    }
}

/// One sentence of a chapter together with what will be synthesized for it.
public struct TTSSentence: Hashable, Sendable {
    /// The sentence in the chapter's SHOWN text (the stored text with the book's text
    /// replacements applied, decision 121): what is highlighted, sought in and spoken.
    public let sentence: Sentence
    /// The sentence's range in the chapter's STORED text: what is persisted or compared with
    /// persisted rows (audio pieces and their entries, listening positions, download ranges
    /// and cursors). It is `OffsetMap.stored(fromShown:)` of `sentence.range`: never empty,
    /// in order with its neighbors' at both bounds, and the same as a neighbor's when both
    /// sentences lie in one replaced stretch. Equal to `sentence.range` for a book without
    /// text replacements.
    public let storedRange: Range<Int>
    /// Empty when the sentence is skipped (needs no audio).
    public let ttsText: String
    /// Nil when the sentence is skipped.
    public let hash: SentenceHash?
    /// What the sentence counts against the request size: the number of characters of its
    /// TTS text unless given explicitly. 0 when skipped.
    public let characterCount: Int

    public init(sentence: Sentence, ttsText: String, characterCount: Int? = nil, storedRange: Range<Int>? = nil) {
        self.sentence = sentence
        self.storedRange = storedRange ?? sentence.range
        self.ttsText = ttsText
        self.hash = ttsText.isEmpty ? nil : SentenceHash(ttsText: ttsText)
        self.characterCount = ttsText.isEmpty ? 0 : max(characterCount ?? ttsText.count, 1)
    }

    public var isSkipped: Bool { ttsText.isEmpty }

    /// The same sentence, at the same place in both texts, with nothing to say.
    public func skipped() -> TTSSentence {
        TTSSentence(sentence: sentence, ttsText: "", storedRange: storedRange)
    }
}

/// Shown text -> TTS text, per sentence (PLAN 6.10). XML escaping happens later, in the provider.
///
/// The "仅朗读" rules (pronunciations) are applied here, to each sentence after the built-in
/// rules. The "显示 + 朗读" rules (text replacements, decision 121) are not: they are applied
/// to the whole chapter before it is split into sentences (`TextReplacer`), and the sentences
/// this pipeline is given are already those of the shown text.
public struct TTSTextPipeline: Sendable {
    /// Version of the built-in rules. They are frozen (see `BuiltInTTSRules`); the hash does
    /// not include this number, so it is for diagnostics only.
    static let builtInRulesVersion = BuiltInTTSRules.version

    private let ttsRules: [CompiledRule]
    private let replacer: TextReplacer

    /// Keeps the enabled, valid rules that are global or belong to `bookID`, in the given order.
    public init(rules: [ReplacementRule] = [], bookID: String? = nil) {
        let active = rules.filter { $0.isEnabled && ($0.bookID == nil || $0.bookID == bookID) }
        ttsRules = active.filter { $0.scope == .ttsOnly }.compactMap(CompiledRule.init)
        replacer = TextReplacer(rules: rules, bookID: bookID)
    }

    /// True when a pronunciation rule is a regex: preparing a chapter may then take any
    /// time at all (a rule has no time limit, decision 121), so whoever prepares one that
    /// others wait for does it where it can be given up (`prepareUnlessCancelled`). Without
    /// one the work is linear in the text.
    public var hasRegexPronunciations: Bool { ttsRules.contains(where: \.isRegex) }

    /// The text to synthesize for one shown sentence: built-in rules, then the "仅朗读" rules.
    /// Empty = skip the sentence.
    ///
    /// Runs to its end whatever happens to the task, and has no time limit: with a pattern
    /// that backtracks without end it does not return. `ttsTextUnlessCancelled` is for
    /// whoever must be able to give the work up.
    public func ttsText(for sentenceText: String) -> String {
        // Not nil: without `stoppingWhenCancelled` nothing is given up.
        ttsText(for: sentenceText, stoppingWhenCancelled: false) ?? ""
    }

    /// `ttsText`, given up when the current task is canceled (decision 121): inside a regex
    /// rule wherever the expression reports its progress, as `TextReplacer
    /// .applyUnlessCancelled` is. The text is the same as `ttsText` gives whenever it ends.
    public func ttsTextUnlessCancelled(for sentenceText: String) throws(CancellationError) -> String {
        guard let text = ttsText(for: sentenceText, stoppingWhenCancelled: true) else { throw CancellationError() }
        return text
    }

    /// Nil when given up.
    private func ttsText(for sentenceText: String, stoppingWhenCancelled: Bool) -> String? {
        var text = BuiltInTTSRules.apply(sentenceText)
        guard !text.isEmpty, !ttsRules.isEmpty else { return text }
        for rule in ttsRules {
            guard let replaced = rule.apply(to: text, stoppingWhenCancelled: stoppingWhenCancelled) else { return nil }
            text = replaced
        }
        text = BuiltInTTSRules.collapseWhitespace(text)
        return BuiltInTTSRules.hasSpeakableContent(text) ? text : ""
    }

    /// Only the built-in rules.
    public static func builtInTTSText(for sentenceText: String) -> String {
        BuiltInTTSRules.apply(sentenceText)
    }

    func hash(of ttsText: String) -> SentenceHash {
        SentenceHash(ttsText: ttsText)
    }

    /// A chapter's stored text with the "显示 + 朗读" rules applied, as `TextReplacer` applies
    /// them (decision 121), for callers that need the text alone. Positions do not carry
    /// over: whoever holds positions takes the `ShownChapter` and its `OffsetMap` from
    /// `TextReplacer.apply` instead.
    public func displayText(for text: String) -> String {
        replacer.apply(to: ChapterContent(title: "", text: text)).content.text
    }

    /// TTS text and hash for every sentence of a chapter. `chapterText` is the shown text the
    /// sentences were split from; `offsets` is its map to the stored text (nil for a chapter
    /// shown as stored), from which each sentence takes its `storedRange`.
    ///
    /// Runs to its end, as `ttsText` does; `prepareUnlessCancelled` can be given up.
    public func prepare(_ sentences: [Sentence], in chapterText: String, offsets: OffsetMap? = nil) -> [TTSSentence] {
        // Not nil: without `stoppingWhenCancelled` nothing is given up.
        prepare(sentences, in: chapterText, offsets: offsets, stoppingWhenCancelled: false) ?? []
    }

    /// `prepare`, given up when the current task is canceled (decision 121): between two
    /// sentences, and inside a regex rule wherever the expression reports its progress. The
    /// library prepares its chapters with this one, in a task it cancels when the book's
    /// rules change or nobody waits for the chapter any more: a pronunciation rule has no
    /// time limit either, and this is the way out of one that takes too long.
    public func prepareUnlessCancelled(
        _ sentences: [Sentence], in chapterText: String, offsets: OffsetMap? = nil
    ) throws(CancellationError) -> [TTSSentence] {
        guard let prepared = prepare(sentences, in: chapterText, offsets: offsets, stoppingWhenCancelled: true) else {
            throw CancellationError()
        }
        return prepared
    }

    /// Nil when given up.
    private func prepare(
        _ sentences: [Sentence], in chapterText: String, offsets: OffsetMap?, stoppingWhenCancelled: Bool
    ) -> [TTSSentence]? {
        let units = Array(chapterText.utf16)
        let offsets = offsets.flatMap { $0.isIdentity ? nil : $0 }
        var prepared: [TTSSentence] = []
        prepared.reserveCapacity(sentences.count)
        for sentence in sentences {
            // A literal rule and the built-in ones never ask: asked here, once per sentence.
            if stoppingWhenCancelled, Task.isCancelled { return nil }
            let range = sentence.range.clamped(to: 0..<units.count)
            let text = String(decoding: units[range], as: UTF16.self)
            guard let ttsText = ttsText(for: text, stoppingWhenCancelled: stoppingWhenCancelled) else { return nil }
            prepared.append(TTSSentence(
                sentence: sentence, ttsText: ttsText, storedRange: offsets?.stored(fromShown: sentence.range)))
        }
        return prepared
    }
}

/// One user rule, ready to match (PLAN 6.10, decision 121).
struct CompiledRule: Sendable {
    enum Matcher: Sendable {
        case literal(pattern: String, replacement: String)
        case regex(NSRegularExpression, template: String)
    }

    /// One change to a text: a UTF-16 range of it (never empty) and what replaces it.
    struct Match: Equatable {
        var range: Range<Int>
        var replacement: [UInt16]
    }

    /// One part of a regex rule's template: text written as it stands (already as
    /// `TextReplacer.written` gives it), or the text of a capture group (`$1`).
    enum TemplatePiece: Sendable, Equatable {
        case text([UInt16])
        case group(Int)
    }

    let matcher: Matcher
    /// A literal rule's pattern as UTF-16 units, as it is compared with a whole text
    /// (`matches`): in NFC for a text rule, since the stored text is.
    private let literalUnits: [UInt16]
    /// A regex rule's template in parts (`templatePieces`), from which `addChanges` finds the
    /// captures a match keeps where they are. Empty for a literal rule.
    private let template: [TemplatePiece]
    /// False for a template of text alone: a match then keeps no capture.
    private let templateWritesGroups: Bool

    /// Nil for a rule that fails `ReplacementRule.validate()`.
    init?(_ rule: ReplacementRule) {
        guard !rule.pattern.isEmpty else { return nil }
        if rule.isRegex {
            guard let regex = try? NSRegularExpression(pattern: rule.pattern, options: rule.regexOptions) else { return nil }
            matcher = .regex(regex, template: rule.replacement)
            literalUnits = []
            template = Self.templatePieces(rule.replacement, groups: regex.numberOfCaptureGroups)
            templateWritesGroups = template.contains { if case .group = $0 { true } else { false } }
        } else {
            matcher = .literal(pattern: rule.pattern, replacement: rule.replacement)
            let pattern = rule.scope == .displayAndTTS ? rule.pattern.precomposedStringWithCanonicalMapping : rule.pattern
            literalUnits = Array(pattern.utf16)
            template = []
            templateWritesGroups = false
        }
    }

    var isRegex: Bool {
        if case .regex = matcher { true } else { false }
    }

    /// The speech path: every match in one sentence's text replaced. Nil when the matching
    /// was given up because the current task was canceled, which happens only with
    /// `stoppingWhenCancelled`.
    ///
    /// A regex writes exactly what `NSRegularExpression.stringByReplacingMatches` writes,
    /// which this stands in for: every match left to right without overlap, those of no
    /// text included (`x*` writes its template between every two characters), each replaced
    /// by the expression's own reading of the template. That method cannot be stopped,
    /// though, and a pronunciation rule has no time limit either (decision 121): a pattern
    /// with nested repetition may in effect never end on one sentence. So the matches are
    /// enumerated with `.reportProgress`, as `forEachMatch` does for a text rule, and the
    /// task's cancellation is read wherever the expression reports, also inside one attempt.
    func apply(to text: String, stoppingWhenCancelled: Bool) -> String? {
        switch matcher {
        case .literal(let pattern, let replacement):
            return text.replacingOccurrences(of: pattern, with: replacement, options: .literal)
        case .regex(let regex, let template):
            let string = text as NSString
            var replaced: NSMutableString?
            var end = 0
            var finished = true
            regex.enumerateMatches(
                in: text, options: [.reportProgress], range: NSRange(location: 0, length: string.length)
            ) { result, _, stop in
                if stoppingWhenCancelled, Task.isCancelled {
                    finished = false
                    stop.pointee = true
                    return
                }
                guard let result, result.range.location != NSNotFound else { return }
                let output = replaced ?? NSMutableString()
                replaced = output
                output.append(string.substring(with: NSRange(location: end, length: result.range.location - end)))
                output.append(regex.replacementString(for: result, in: text, offset: 0, template: template))
                end = result.range.location + result.range.length
            }
            guard finished else { return nil }
            // Nothing matched: the sentence as it was.
            guard let replaced else { return text }
            replaced.append(string.substring(from: end))
            return replaced as String
        }
    }

    /// What the rule changes in a whole text, left to right and not overlapping, written as
    /// `TextReplacer` writes it (`TextReplacer.written`). The rule's matches are taken left to
    /// right without overlap, and a match of no text (a pattern like `x*` matches at every
    /// place) is left out: nothing is ever inserted between two characters.
    ///
    /// Each match is given as the SMALLEST changes that make it (decision 121): the text a
    /// match keeps is not part of any of them, so that a place in kept text stays that place
    /// (`OffsetMap` moves every place inside an edit to the edit's start). See `minimal` and
    /// `addChanges`. A match that writes its own text gives none.
    /// Nil when the matching was given up (`stoppingWhenCancelled`).
    func matches(in units: [UInt16], stoppingWhenCancelled: Bool) -> [Match]? {
        var matches: [Match] = []
        let finished = forEachMatch(in: units, stoppingWhenCancelled: stoppingWhenCancelled) { _, addChanges in
            addChanges(&matches)
        }
        return finished ? matches : nil
    }

    /// The number of the rule's matches in a whole text: whole matches, however many
    /// changes `matches(in:stoppingWhenCancelled:)` makes of each. Nil when the matching was
    /// given up.
    func matchCount(in units: [UInt16], stoppingWhenCancelled: Bool) -> Int? {
        var count = 0
        let finished = forEachMatch(in: units, stoppingWhenCancelled: stoppingWhenCancelled) { _, _ in count += 1 }
        return finished ? count : nil
    }

    /// Calls `body` with each match's range and a closure that adds its changes to a list.
    /// True when every match was found; false when the matching was given up because the
    /// current task was canceled, which happens only with `stoppingWhenCancelled`.
    ///
    /// A rule has no time limit (decision 121): whoever asked for the text waits for it,
    /// however slow the pattern. `NSRegularExpression` has no way out of its own, though,
    /// and a pattern with nested repetition may in effect never end on a long chapter. With
    /// `.reportProgress` it calls back during long matching, also inside one attempt, and
    /// stops when told to: there the task's cancellation is read, so that work nobody
    /// waits for any more (the rules changed, the editor's user typed on) frees its thread.
    /// A literal pattern is compared unit by unit, which is linear in practice, and never
    /// asks.
    func forEachMatch(
        in units: [UInt16], stoppingWhenCancelled: Bool, _ body: (Range<Int>, (inout [Match]) -> Void) -> Void
    ) -> Bool {
        guard !units.isEmpty else { return true }
        switch matcher {
        case .literal(_, let replacement):
            let pattern = literalUnits
            guard let first = pattern.first, pattern.count <= units.count else { return true }
            // The same changes at every match, found once in the pattern itself.
            let whole = Match(range: 0..<pattern.count, replacement: TextReplacer.written(replacement))
            let changes = Self.minimal([whole], within: whole.range, of: pattern) ?? [whole]
            units.withUnsafeBufferPointer { text in
                pattern.withUnsafeBufferPointer { pattern in
                    let last = text.count - pattern.count
                    var index = 0
                    scan: while index <= last {
                        guard text[index] == first else { index += 1; continue }
                        for offset in 1..<pattern.count where text[index + offset] != pattern[offset] {
                            index += 1
                            continue scan
                        }
                        let start = index
                        body(start..<start + pattern.count) { matches in
                            for change in changes {
                                matches.append(Match(
                                    range: start + change.range.lowerBound..<start + change.range.upperBound,
                                    replacement: change.replacement))
                            }
                        }
                        index += pattern.count
                    }
                }
            }
            return true
        case .regex(let regex, let template):
            // A string of the units themselves: matching a bridged Swift string would
            // convert on every access.
            let string = units.withUnsafeBufferPointer { NSString(characters: $0.baseAddress!, length: $0.count) } as String
            var finished = true
            regex.enumerateMatches(
                in: string, options: [.reportProgress], range: NSRange(location: 0, length: units.count)
            ) { result, _, stop in
                if stoppingWhenCancelled, Task.isCancelled {
                    finished = false
                    stop.pointee = true
                    return
                }
                guard let result, result.range.location != NSNotFound, result.range.length > 0 else { return }
                body(result.range.location..<result.range.location + result.range.length) { matches in
                    addChanges(for: result, in: string, of: units, regex: regex, template: template, to: &matches)
                }
            }
            return finished
        }
    }

    // MARK: - The smallest changes (decision 121)

    /// A regex template in parts: `$n` is capture group n (as many digits as still name a
    /// group of the pattern), `\` writes the character after it, everything else is text.
    /// This reads a template as `NSRegularExpression` does in the common cases, and need not
    /// in the others: `addChanges` compares what the parts give with what the regex itself
    /// writes, and takes the match whole when they differ.
    static func templatePieces(_ template: String, groups: Int) -> [TemplatePiece] {
        let units = Array(template.utf16)
        var pieces: [TemplatePiece] = []
        var text: [UInt16] = []
        func endText() {
            guard !text.isEmpty else { return }
            pieces.append(.text(TextReplacer.written(String(decoding: text, as: UTF16.self))))
            text = []
        }
        func digit(at index: Int) -> Int? {
            index < units.count && (0x30...0x39).contains(units[index]) ? Int(units[index]) - 0x30 : nil
        }
        var index = 0
        while index < units.count {
            if units[index] == 0x5C, index + 1 < units.count {
                text.append(units[index + 1])
                index += 2
            } else if units[index] == 0x24, var group = digit(at: index + 1) {
                index += 2
                while let next = digit(at: index), group * 10 + next <= groups {
                    group = group * 10 + next
                    index += 1
                }
                endText()
                pieces.append(.group(group))
            } else {
                text.append(units[index])
                index += 1
            }
        }
        endText()
        return pieces
    }

    /// Adds the changes one regex match makes in `units` (`string` is the same text).
    ///
    /// A capture the template writes back (`$1`) is KEPT, not replaced, when it has text,
    /// lies in the match after the capture kept before it, and is written exactly as it
    /// stands (`isWrittenAsIs`; a capture holding a picture is not, the picture goes).
    /// What lies between the kept captures is replaced by what the template writes there. So
    /// `「([^」]*)」` -> `“$1”` changes the two quotation marks and nothing of the speech
    /// between them, however long it is, and a place in the speech stays where it was.
    ///
    /// What the changes make of the match is compared with what `NSRegularExpression` writes
    /// for it; when the two differ (a template read differently than `templatePieces` reads
    /// it, characters that compose across a capture's bounds), the match is replaced whole
    /// by the regex's own text. Either way the text written is the regex's.
    private func addChanges(
        for result: NSTextCheckingResult, in string: String, of units: [UInt16], regex: NSRegularExpression, template: String,
        to matches: inout [Match]
    ) {
        let match = result.range.location..<result.range.location + result.range.length
        let whole = Match(
            range: match,
            replacement: TextReplacer.written(regex.replacementString(for: result, in: string, offset: 0, template: template)))
        /// The match replaced whole, less what it begins and ends with as it was.
        func addWhole() {
            let change = Self.trimmed(whole, of: units)
            if !change.range.isEmpty {
                matches.append(change)
            } else if !change.replacement.isEmpty {
                matches.append(contentsOf: Self.minimal([whole], within: match, of: units) ?? [whole])
            }
        }
        guard templateWritesGroups, !units[match].elementsEqual(whole.replacement) else { return addWhole() }

        var changes: [Match] = []
        var pending: [UInt16] = []
        var cursor = match.lowerBound
        for piece in self.template {
            switch piece {
            case .text(let text):
                pending.append(contentsOf: text)
            case .group(let number):
                guard number < result.numberOfRanges else { continue }
                let group = result.range(at: number)
                guard group.location != NSNotFound, group.length > 0 else { continue }
                let range = group.location..<group.location + group.length
                if range.lowerBound >= cursor, range.upperBound <= match.upperBound, Self.isWrittenAsIs(units[range]) {
                    changes.append(Match(range: cursor..<range.lowerBound, replacement: pending))
                    pending = []
                    cursor = range.upperBound
                } else {
                    pending.append(contentsOf: TextReplacer.written(String(decoding: units[range], as: UTF16.self)))
                }
            }
        }
        guard !changes.isEmpty else { return addWhole() }
        changes.append(Match(range: cursor..<match.upperBound, replacement: pending))

        // What the changes write, kept text and replacements in turn, against the regex's own.
        let expected = whole.replacement
        var written = 0
        var end = match.lowerBound
        var agrees = true
        for change in changes {
            let kept = units[end..<change.range.lowerBound]
            let upper = written + kept.count + change.replacement.count
            guard upper <= expected.count, expected[written..<written + kept.count].elementsEqual(kept),
                  expected[written + kept.count..<upper].elementsEqual(change.replacement)
            else {
                agrees = false
                break
            }
            written = upper
            end = change.range.upperBound
        }
        guard agrees, written == expected.count, let minimal = Self.minimal(changes, within: match, of: units) else {
            return addWhole()
        }
        matches.append(contentsOf: minimal)
    }

    /// True when `TextReplacer.written` leaves `units` as they are, so that writing them
    /// back is keeping them. Text made only of characters that are certainly in NFC and are
    /// neither a picture nor a line separator (ASCII, Latin-1 and the other characters below
    /// U+0300, common punctuation, CJK ideographs and full-width forms) is known to be
    /// without converting it; anything else is converted and compared.
    private static func isWrittenAsIs(_ units: ArraySlice<UInt16>) -> Bool {
        let plain = units.allSatisfy { unit in
            switch unit {
            case 0x09, 0x0A, 0x20...0x7E, 0xA0..<0x300, 0x2010...0x2027, 0x2030...0x205E, 0x3000...0x3029,
                0x3400...0x4DBF, 0x4E00...0x9FFF, 0xFF01...0xFF5E:
                true
            default: false
            }
        }
        return plain || TextReplacer.written(String(decoding: units, as: UTF16.self)).elementsEqual(units)
    }

    /// `changes` (ranges of `units` inside `match`, in order, apart or abutting, with their
    /// replacements) as the smallest changes that write the same text, each with a
    /// non-empty range as `Match` and `OffsetMap` require:
    ///
    /// - What a change's replacement begins or ends with in common with the text it replaces
    ///   is kept instead (not half of a surrogate pair): 张三 -> 张三丰 changes 三 into 三丰,
    ///   and a change that writes its own text is none.
    /// - A change left with no text to replace is an insertion, which the map cannot hold.
    ///   It takes one kept character beside it into its range and writes it back: the one
    ///   before it, so that everything up to the insertion ends where it ended and what
    ///   follows starts at its own first character (a line break put between two sentences
    ///   leaves both their stored ranges exact); the one after it when the inserted text ends
    ///   with an opening mark, which belongs to what follows, or when nothing is kept before
    ///   it in the match. With no kept character on either side it joins the change before.
    ///
    /// Nil when an insertion finds no room at all, which no well-formed input gives; the
    /// caller then replaces the match whole.
    static func minimal(_ changes: [Match], within match: Range<Int>, of units: [UInt16]) -> [Match]? {
        var result: [Match] = []
        result.reserveCapacity(changes.count)
        for (index, change) in changes.enumerated() {
            var change = trimmed(change, of: units)
            guard change.range.isEmpty else {
                result.append(change)
                continue
            }
            guard !change.replacement.isEmpty else { continue }
            // Kept text reaches from `floor` to the insertion and from there to `ceiling`.
            let place = change.range.lowerBound
            let floor = result.last?.range.upperBound ?? match.lowerBound
            let ceiling = index + 1 < changes.count ? changes[index + 1].range.lowerBound : match.upperBound
            var before = place > floor ? 1 : 0
            if before == 1, place - 2 >= floor, isLowSurrogate(units[place - 1]), isHighSurrogate(units[place - 2]) { before = 2 }
            var after = place < ceiling ? 1 : 0
            if after == 1, place + 2 <= ceiling, isHighSurrogate(units[place]), isLowSurrogate(units[place + 1]) { after = 2 }
            let leads = change.replacement.last.map(isOpeningMark) ?? false
            if after > 0, leads || before == 0 {
                change = Match(range: place..<place + after, replacement: change.replacement + units[place..<place + after])
                result.append(change)
            } else if before > 0 {
                change = Match(range: place - before..<place, replacement: units[place - before..<place] + change.replacement)
                result.append(change)
            } else if let last = result.indices.last, result[last].range.upperBound == place {
                result[last].replacement.append(contentsOf: change.replacement)
            } else {
                return nil
            }
        }
        return result
    }

    /// `change` without what its replacement and the text it replaces begin and end with in
    /// common.
    private static func trimmed(_ change: Match, of units: [UInt16]) -> Match {
        let range = change.range
        let replacement = change.replacement
        let limit = min(range.count, replacement.count)
        var prefix = 0
        while prefix < limit, units[range.lowerBound + prefix] == replacement[prefix] { prefix += 1 }
        if prefix > 0, isHighSurrogate(replacement[prefix - 1]) { prefix -= 1 }
        var suffix = 0
        while suffix < limit - prefix, units[range.upperBound - 1 - suffix] == replacement[replacement.count - 1 - suffix] {
            suffix += 1
        }
        if suffix > 0, isLowSurrogate(replacement[replacement.count - suffix]) { suffix -= 1 }
        guard prefix > 0 || suffix > 0 else { return change }
        return Match(
            range: range.lowerBound + prefix..<range.upperBound - suffix,
            replacement: Array(replacement[prefix..<replacement.count - suffix]))
    }

    private static func isHighSurrogate(_ unit: UInt16) -> Bool { (0xD800...0xDBFF).contains(unit) }
    private static func isLowSurrogate(_ unit: UInt16) -> Bool { (0xDC00...0xDFFF).contains(unit) }

    /// “ ‘ 「 『 （ 【 《 〔 〈 〖 ［ ｛ ( [ { — the marks the sentence splitter opens a
    /// sentence with (the ASCII quotes, which open and close alike, are not among them).
    private static func isOpeningMark(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x201C, 0x2018, 0x300C, 0x300E, 0xFF08, 0x3010, 0x300A, 0x3014, 0x3008, 0x3016, 0xFF3B, 0xFF5B, 0x28, 0x5B, 0x7B:
            true
        default: false
        }
    }
}
