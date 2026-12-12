/// One sentence of a chapter's display text.
public struct Sentence: Hashable, Sendable {
    /// UTF-16 offsets in the chapter text. Never contains "\n".
    public let range: Range<Int>
    /// Number of "\n" before the sentence (index of its paragraph).
    public let paragraphIndex: Int

    public init(range: Range<Int>, paragraphIndex: Int) {
        self.range = range
        self.paragraphIndex = paragraphIndex
    }
}

extension RandomAccessCollection where Element == Sentence, Index == Int {
    /// The sentence a position in the text belongs to: the one whose range holds
    /// `utf16Offset`; for an offset between sentences (a "\n") or past the last one, the
    /// next sentence or else the last. Nil when there is none. The reader's selection
    /// (`ChapterText.sentenceRange(containing:)`) and listening
    /// (`PreparedChapter.sentenceIndex(containing:)`) both go by it, so that 从这里朗读 on a
    /// selected sentence reads exactly that sentence first.
    public func index(containing utf16Offset: Int) -> Int? {
        guard !isEmpty else { return nil }
        var low = startIndex
        var high = endIndex
        // The first sentence that ends after the offset.
        while low < high {
            let middle = low + (high - low) / 2
            if self[middle].range.upperBound <= utf16Offset { low = middle + 1 } else { high = middle }
        }
        return Swift.min(low, endIndex - 1)
    }
}

/// Deterministic punctuation-based sentence splitter (PLAN 4.1).
///
/// Guarantees, for any input:
/// - sentences are in text order, non-empty, and never cross a "\n";
/// - inside a paragraph they are contiguous, so together they cover every non-newline
///   UTF-16 unit exactly once (whitespace after a sentence belongs to that sentence);
/// - no sentence is longer than `maxSentenceLength` UTF-16 units;
/// - no boundary falls inside a surrogate pair.
public struct SentenceSplitter: Sendable {
    public let maxSentenceLength: Int
    public let minFragmentLength: Int

    /// Lengths are in UTF-16 units. `maxSentenceLength` is raised to at least 2 and
    /// `minFragmentLength` limited to half of it, so the guarantees above always hold.
    public init(maxSentenceLength: Int = RequestSize.longestSentenceCharacters, minFragmentLength: Int = 8) {
        self.maxSentenceLength = max(maxSentenceLength, 2)
        self.minFragmentLength = min(max(minFragmentLength, 0), self.maxSentenceLength / 2)
    }

    public func sentences(in text: String) -> [Sentence] {
        let units = Array(text.utf16)
        var result: [Sentence] = []
        var paragraphIndex = 0
        var start = 0
        for index in 0...units.count where index == units.count || units[index] == Unit.newline {
            if index > start {
                for range in split(paragraph: start..<index, in: units) {
                    result.append(Sentence(range: range, paragraphIndex: paragraphIndex))
                }
            }
            paragraphIndex += 1
            start = index + 1
        }
        return result
    }

    // MARK: - Paragraph pipeline

    private func split(paragraph: Range<Int>, in units: [UInt16]) -> [Range<Int>] {
        var pieces: [Range<Int>] = []
        var start = paragraph.lowerBound
        for end in sentenceEnds(in: paragraph, units) {
            splitLong(start..<end, units, into: &pieces)
            start = end
        }
        return attachShortFragments(groupShortRuns(pieces))
    }

    /// Offsets just past each sentence (terminators, closing quotes and trailing whitespace
    /// included). The last element is always the paragraph end.
    private func sentenceEnds(in paragraph: Range<Int>, _ units: [UInt16]) -> [Int] {
        let end = paragraph.upperBound
        var ends: [Int] = []
        var insideASCIIQuote = false
        var index = paragraph.lowerBound
        /// Where the sentence being read began: after the last end, or at the paragraph start.
        var sentenceStart = paragraph.lowerBound

        while index < end {
            let unit = units[index]
            let runStart = index
            if unit == Unit.asciiQuote {
                insideASCIIQuote.toggle()
                index += 1
                continue
            }

            var cursor: Int
            if Unit.isTerminator(unit) {
                cursor = index + 1
            } else if unit == Unit.period {
                var runEnd = index + 1
                while runEnd < end && units[runEnd] == Unit.period { runEnd += 1 }
                if runEnd - index >= 2 {
                    cursor = runEnd // "..." used as an ellipsis
                } else if isSentenceFinalPeriod(at: index, in: paragraph, units) {
                    cursor = index + 1
                } else {
                    index += 1
                    continue
                }
            } else {
                index += 1
                continue
            }

            // A run such as "……", "？！" or "?!" stays together.
            while cursor < end,
                  Unit.isTerminator(units[cursor]) || units[cursor] == Unit.period || Unit.isExtender(units[cursor]) {
                cursor += 1
            }
            let terminatorsEnd = cursor

            // Closing quotes and brackets belong to the sentence they close.
            // An ASCII double quote only closes if one is open.
            var quoteStillOpen = insideASCIIQuote
            while cursor < end {
                if units[cursor] == Unit.asciiQuote {
                    guard quoteStillOpen else { break }
                    quoteStillOpen = false
                } else if !Unit.isCloser(units[cursor]) {
                    break
                }
                cursor += 1
            }

            // "?q=1", "wait...what": an ASCII terminator glued to a word is not a sentence end.
            if cursor == terminatorsEnd, cursor < end,
               units[terminatorsEnd - 1] < 0x80, Unit.isASCIIAlphanumeric(units[cursor]) {
                index = terminatorsEnd
                continue
            }

            insideASCIIQuote = quoteStillOpen
            let spacesStart = cursor
            while cursor < end && Unit.isSpace(units[cursor]) { cursor += 1 }
            index = cursor
            // `"Why?" she asked.`: a space and a lowercase letter mean the sentence goes on.
            if cursor > spacesStart, cursor < end, Unit.isASCIILowercase(units[cursor]) { continue }
            // “……: a run with nothing but opening quotes before it opens the sentence it is in.
            if units[sentenceStart..<runStart].allSatisfy({ Unit.isOpener($0) || Unit.isSpace($0) }) { continue }
            if cursor < end {
                ends.append(cursor)
                sentenceStart = cursor
            }
        }

        ends.append(end)
        return ends
    }

    /// Decides whether a single ASCII "." ends a sentence.
    private func isSentenceFinalPeriod(at index: Int, in paragraph: Range<Int>, _ units: [UInt16]) -> Bool {
        let lower = paragraph.lowerBound
        let end = paragraph.upperBound
        guard index + 1 < end else { return true }
        let next = units[index + 1]

        // "3.14", "example.com", "U.S", "etc.,"
        if Unit.isASCIIAlphanumeric(next) || Unit.isClauseMark(next) { return false }

        var tokenStart = index
        while tokenStart > lower && Unit.isASCIILetter(units[tokenStart - 1]) { tokenStart -= 1 }
        let tokenLength = index - tokenStart
        if tokenLength > 0 {
            let standsAlone = tokenStart == lower || !Unit.isASCIIAlphanumeric(units[tokenStart - 1])
            // Second part of a dotted abbreviation: "e.g.", "U.S.", "a.m.", "Ph.D."
            if tokenLength <= 3, tokenStart - 2 >= lower,
               units[tokenStart - 1] == Unit.period, Unit.isASCIILetter(units[tokenStart - 2]) {
                return false
            }
            // An initial: "J. K. Rowling" (but "I." usually ends a sentence).
            if tokenLength == 1, standsAlone,
               Unit.isASCIIUppercase(units[tokenStart]), units[tokenStart] != 0x49 {
                return false
            }
            if standsAlone {
                let token = String(decoding: units[tokenStart..<index], as: UTF16.self).lowercased()
                if Self.abbreviations.contains(token) { return false }
            }
        }
        return true
    }

    private static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "prof", "sr", "jr", "st", "mt", "vs",
        "gen", "col", "lt", "sgt", "capt", "rev", "hon",
        "fig", "vol", "inc", "ltd", "co", "corp", "dept", "approx",
    ]

    // MARK: - Long sentences

    private func splitLong(_ range: Range<Int>, _ units: [UInt16], into pieces: inout [Range<Int>]) {
        guard range.count > maxSentenceLength else {
            pieces.append(range)
            return
        }
        let cut = bestCut(in: range, units)
        splitLong(range.lowerBound..<cut, units, into: &pieces)
        splitLong(cut..<range.upperBound, units, into: &pieces)
    }

    /// A cut strictly inside `range`: after the clause mark nearest the middle, else after the
    /// whitespace nearest the middle, else at the middle itself.
    private func bestCut(in range: Range<Int>, _ units: [UInt16]) -> Int {
        let end = range.upperBound
        let middle = range.lowerBound + range.count / 2
        // Keep both halves at least a fragment long. range.count > 2 * minFragmentLength here.
        let margin = max(minFragmentLength, 1)
        let allowed = (range.lowerBound + margin)...(end - margin)

        var clauseCut: Int?
        var spaceCut: Int?
        func consider(_ candidate: Int, _ best: inout Int?) {
            guard allowed.contains(candidate) else { return }
            if let current = best, abs(current - middle) < abs(candidate - middle) { return }
            best = candidate // ties go to the later cut
        }

        var index = range.lowerBound
        while index < end {
            let unit = units[index]
            if Unit.isSpace(unit) {
                var cursor = index + 1
                while cursor < end && Unit.isSpace(units[cursor]) { cursor += 1 }
                consider(cursor, &spaceCut)
                index = cursor
            } else if Unit.isFullWidthClauseMark(unit)
                        || (Unit.isASCIIClauseMark(unit) && index + 1 < end && Unit.isSpace(units[index + 1])) {
                var cursor = index + 1
                while cursor < end && Unit.isCloser(units[cursor]) { cursor += 1 }
                while cursor < end && Unit.isSpace(units[cursor]) { cursor += 1 }
                consider(cursor, &clauseCut)
                index = cursor
            } else {
                index += 1
            }
        }
        if let cut = clauseCut ?? spaceCut { return cut }
        return hardCut(near: middle, in: range, units)
    }

    /// Last resort for text with no usable punctuation or spaces. Never inside a surrogate pair;
    /// avoids splitting combining sequences when a clean spot is close.
    private func hardCut(near middle: Int, in range: Range<Int>, _ units: [UInt16]) -> Int {
        func splitsCluster(_ cut: Int) -> Bool {
            Unit.isLowSurrogate(units[cut]) || Unit.isExtender(units[cut]) || units[cut - 1] == Unit.zeroWidthJoiner
        }
        var cut = middle
        let floor = max(range.lowerBound + 1, middle - 16)
        while cut > floor && splitsCluster(cut) { cut -= 1 }
        if !splitsCluster(cut) { return cut }

        // range.count >= 3 here, so one of these is strictly inside the range.
        guard Unit.isLowSurrogate(units[middle]) else { return middle }
        return middle - 1 > range.lowerBound ? middle - 1 : middle + 1
    }

    // MARK: - Short fragments

    /// Joins runs of consecutive short pieces until each group reaches `minFragmentLength`.
    private func groupShortRuns(_ pieces: [Range<Int>]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var index = 0
        while index < pieces.count {
            var current = pieces[index]
            index += 1
            while current.count < minFragmentLength, index < pieces.count,
                  pieces[index].count < minFragmentLength,
                  current.count + pieces[index].count <= maxSentenceLength {
                current = current.lowerBound..<pieces[index].upperBound
                index += 1
            }
            result.append(current)
        }
        return result
    }

    /// Attaches each remaining short piece to the sentence before it (so “……！”他说。 stays whole),
    /// or to the one after it when there is none before or it would grow too long.
    private func attachShortFragments(_ pieces: [Range<Int>]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var index = 0
        while index < pieces.count {
            var current = pieces[index]
            index += 1
            if current.count < minFragmentLength {
                if let previous = result.last, previous.count + current.count <= maxSentenceLength {
                    result[result.count - 1] = previous.lowerBound..<current.upperBound
                    continue
                }
                if index < pieces.count, current.count + pieces[index].count <= maxSentenceLength {
                    current = current.lowerBound..<pieces[index].upperBound
                    index += 1
                }
            }
            result.append(current)
        }
        return result
    }
}

/// UTF-16 code unit classes used by the splitter. Everything it looks for is in the BMP.
private enum Unit {
    static let newline: UInt16 = 0x0A
    static let period: UInt16 = 0x2E
    static let asciiQuote: UInt16 = 0x22
    static let zeroWidthJoiner: UInt16 = 0x200D

    /// 。 ！ ？ ! ? …
    static func isTerminator(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x3002, 0xFF01, 0xFF1F, 0x21, 0x3F, 0x2026: true
        default: false
        }
    }

    /// ” ’ 」 』 ） 】 》 〕 〉 〗 ］ ｝ ) ] } ' — the ASCII double quote is handled separately.
    static func isCloser(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x201D, 0x2019, 0x300D, 0x300F, 0xFF09, 0x3011, 0x300B, 0x3015, 0x3009, 0x3017, 0xFF3D, 0xFF5D,
             0x29, 0x5D, 0x7D, 0x27: true
        default: false
        }
    }

    /// " “ ‘ 「 『 （ 【 《 〔 〈 〖 ［ ｛ ( [ {
    static func isOpener(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x22, 0x201C, 0x2018, 0x300C, 0x300E, 0xFF08, 0x3010, 0x300A, 0x3014, 0x3008, 0x3016, 0xFF3B, 0xFF5B,
             0x28, 0x5B, 0x7B: true
        default: false
        }
    }

    /// ， 、 ： ；
    static func isFullWidthClauseMark(_ unit: UInt16) -> Bool {
        unit == 0xFF0C || unit == 0x3001 || unit == 0xFF1A || unit == 0xFF1B
    }

    /// , ; :
    static func isASCIIClauseMark(_ unit: UInt16) -> Bool {
        unit == 0x2C || unit == 0x3B || unit == 0x3A
    }

    static func isClauseMark(_ unit: UInt16) -> Bool {
        isFullWidthClauseMark(unit) || isASCIIClauseMark(unit)
    }

    static func isSpace(_ unit: UInt16) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0xA0 || unit == 0x3000
    }

    /// Variation selectors, combining marks, ZWJ: units that must stay with what precedes them.
    static func isExtender(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x0300...0x036F, 0x20D0...0x20FF, 0xFE00...0xFE0F, 0x200D: true
        default: false
        }
    }

    static func isLowSurrogate(_ unit: UInt16) -> Bool { (0xDC00...0xDFFF).contains(unit) }
    static func isASCIIUppercase(_ unit: UInt16) -> Bool { (0x41...0x5A).contains(unit) }
    static func isASCIILowercase(_ unit: UInt16) -> Bool { (0x61...0x7A).contains(unit) }
    static func isASCIILetter(_ unit: UInt16) -> Bool { isASCIIUppercase(unit) || isASCIILowercase(unit) }
    static func isASCIIAlphanumeric(_ unit: UInt16) -> Bool { isASCIILetter(unit) || (0x30...0x39).contains(unit) }
}
