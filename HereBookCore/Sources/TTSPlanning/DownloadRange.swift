import CoreModel
import Foundation

// The text a download covers, from the listening time asked for (design-3 §3.2, §3.5,
// §4.2). Pure: hours to characters at the job speed and the pace, the walk through the
// book's chapters in listening order, the slider's bounds, the end placed at a sentence
// end, and top-up. Every figure that can come from a typed number is capped in `Double`
// before any conversion to `Int`, so 1e20 h, a 40-digit string and infinity give the rest
// of the book and never trap.

/// How fast a voice speaks, as the download estimate needs it.
public struct DownloadPace: Sendable, Hashable {
    /// The script of the book's text, which decides the seed (design-3 §3.5).
    public enum Script: String, Sendable, Hashable, Codable, CaseIterable {
        /// Chinese or Japanese.
        case cjk
        /// Korean. A Hangul syllable is spoken in about the time of a Han character, far
        /// slower than a Latin letter, so the CJK seed is used; it was not measured on
        /// Korean, and the measured pace, which comes from Chinese text, is not used.
        case korean
        /// Anything else. The measured pace, which comes from Chinese text, is not used.
        case other

        /// From the book's language tag ("zh-Hans", "zh-CN", "yue", "ja", "ko"): its
        /// primary subtag, when it names Chinese, Japanese or Korean. Nil for any other tag
        /// and when the book declares none (a TXT book, "und", a wrong tag): use
        /// `detect(in:)` on a sample of its text then, so a tag never makes a Chinese text
        /// count as Latin.
        public init?(bookLanguage: String?) {
            guard let language = bookLanguage?.trimmingCharacters(in: .whitespacesAndNewlines), !language.isEmpty,
                  let primary = language.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first else {
                return nil
            }
            switch primary {
            // Chinese (the macrolanguage and its members, Classical Chinese, the ISO 639-2
            // codes) and Japanese.
            case "zh", "zho", "chi", "cmn", "yue", "wuu", "nan", "hak", "gan", "hsn", "cdo", "cjy", "lzh", "ja", "jpn":
                self = .cjk
            case "ko", "kor": self = .korean
            default: return nil
            }
        }

        /// `.cjk` when Han characters and kana are at least half of the letters in
        /// `sample`; else `.korean` when Hangul (syllables and jamo), with any Han and kana,
        /// is; `.other` otherwise (also for a sample with no letters).
        public static func detect(in sample: String) -> Script {
            var cjk = 0
            var hangul = 0
            var letters = 0
            for scalar in sample.unicodeScalars where scalar.properties.isAlphabetic {
                letters += 1
                switch scalar.value {
                case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3134F: cjk += 1
                case 0xAC00...0xD7A3, 0x1100...0x11FF, 0x3130...0x318F: hangul += 1
                default: break
                }
            }
            guard letters > 0 else { return .other }
            if cjk * 2 >= letters { return .cjk }
            return hangul > 0 && (cjk + hangul) * 2 >= letters ? .korean : .other
        }
    }

    /// Where `secondsPerCharacter` came from.
    public enum Source: String, Sendable, Hashable, Codable, CaseIterable {
        /// The voice's measured pace, at least `minimumMeasuredCharacters` measured.
        case measured
        /// `SynthesisSeeds.audioSecondsPerCharacter` (0.200), for Chinese and Japanese.
        case cjkSeed
        /// The same seed for Korean, which it was not measured on: the sheet says
        /// "(estimated)".
        case koreanSeed
        /// `latinSecondsPerCharacter` (0.065, unmeasured): the sheet says "(estimated)".
        case otherSeed

        /// A seed never measured on the book's script: the sheet says "(estimated)".
        public var isEstimated: Bool { self == .koreanSeed || self == .otherSeed }
    }

    /// The seed for scripts other than Chinese, Japanese and Korean, in audio seconds per
    /// character at 1x. Not measured yet.
    public static let latinSecondsPerCharacter: TimeInterval = 0.065
    /// A measured pace is used only after this many characters were measured.
    public static let minimumMeasuredCharacters = 200

    /// Audio seconds per TTS character at 1x.
    public var secondsPerCharacter: TimeInterval
    public var source: Source
    /// The job speed: the quantized synthesis speed, or 1 for a Fixed Speed voice
    /// (`speed(setting:isFixedSpeed:range:)`). Audio is made at it, so a listening second holds
    /// `speed / secondsPerCharacter` characters.
    public var speed: Double

    public init(secondsPerCharacter: TimeInterval, source: Source, speed: Double) {
        self.secondsPerCharacter = secondsPerCharacter.isFinite && secondsPerCharacter > 0
            ? secondsPerCharacter : SynthesisSeeds.audioSecondsPerCharacter
        self.source = source
        self.speed = speed.isFinite && speed > 0 ? speed : 1
    }

    /// The pace by design-3 §3.5's order: the voice's measured 1x pace (rate-less family)
    /// for Chinese and Japanese when enough was measured; else the seed of the script
    /// (Korean's is the CJK seed, reported as an estimate).
    public static func choose(
        measuredSecondsPerCharacter: TimeInterval?, measuredCharacters: Int, script: Script, speed: Double
    ) -> DownloadPace {
        switch script {
        case .cjk:
            if let measured = measuredSecondsPerCharacter, measured.isFinite, measured > 0,
               measuredCharacters >= minimumMeasuredCharacters {
                return DownloadPace(secondsPerCharacter: measured, source: .measured, speed: speed)
            }
            return DownloadPace(secondsPerCharacter: SynthesisSeeds.audioSecondsPerCharacter, source: .cjkSeed, speed: speed)
        case .korean:
            return DownloadPace(secondsPerCharacter: SynthesisSeeds.audioSecondsPerCharacter, source: .koreanSeed, speed: speed)
        case .other:
            return DownloadPace(secondsPerCharacter: latinSecondsPerCharacter, source: .otherSeed, speed: speed)
        }
    }

    /// The speed a download is made and estimated at: 1 for a Fixed Speed voice (design-2
    /// §1.1, design-3 §3.4), else the setting on the 0.05 grid within `range`, the speeds
    /// the voice makes (`CloudVoiceConfig.speedRange`: 0.5...2, 0.25...4 for an
    /// OpenAI-compatible voice).
    public static func speed(setting: Double, isFixedSpeed: Bool, range: ClosedRange<Double>) -> Double {
        guard !isFixedSpeed, setting.isFinite else { return 1 }
        return (min(max(setting, range.lowerBound), range.upperBound) * 20).rounded() / 20
    }

    /// TTS characters heard in `seconds` of listening, in `Double` (may be infinite).
    public func characters(forListeningSeconds seconds: Double) -> Double {
        max(seconds, 0) * speed / secondsPerCharacter
    }

    /// Listening seconds of `characters` TTS characters.
    public func listeningSeconds(forCharacters characters: Double) -> Double {
        max(characters, 0) * secondsPerCharacter / speed
    }
}

/// The book as the download walk sees it: chapters in index order with their display
/// lengths, and the frozen title and front-matter choices of the download.
public struct DownloadBook: Sendable, Hashable {
    public struct Chapter: Sendable, Hashable {
        public var index: Int
        /// UTF-16 length of the chapter's stored text (`ChapterOutline.utf16Length`).
        public var utf16Length: Int
        /// UTF-16 length of the heading at its start (the title sentences), which is spoken
        /// only while chapter titles are spoken. 0 for a chapter with no heading.
        public var titleUTF16Length: Int
        public var isFrontMatter: Bool

        public init(index: Int, utf16Length: Int, titleUTF16Length: Int = 0, isFrontMatter: Bool = false) {
            self.index = index
            self.utf16Length = max(utf16Length, 0)
            self.titleUTF16Length = min(max(titleUTF16Length, 0), max(utf16Length, 0))
            self.isFrontMatter = isFrontMatter
        }
    }

    /// In index order.
    public let chapters: [Chapter]
    public let speaksChapterTitles: Bool
    public let skipsFrontMatter: Bool
    /// TTS characters per display UTF-16 unit, sampled once from the start chapter's
    /// prepared text (rules skip URLs and similar, so it is a little under 1). Display text
    /// overstates TTS text slightly, so the range errs long, which is the safe direction.
    public let ttsPerDisplayUnit: Double
    /// Built once, so that a lookup, the next chapter and the rest of the book cost O(1)
    /// and a walk is linear in the chapters it passes (the Download sheet walks on every
    /// slider step, on the main actor).
    private let lookup: Lookup

    /// Positions in `chapters`.
    private struct Lookup: Sendable, Hashable {
        /// The first position of each chapter index.
        var positions: [Int: Int] = [:]
        /// The position of the chapter listening goes on with after each position.
        var next: [Int?] = []
        /// Display units spoken in every chapter listened to after each position.
        var unitsAfter: [Double] = []
    }

    public init(chapters: [Chapter], speaksChapterTitles: Bool, skipsFrontMatter: Bool, ttsPerDisplayUnit: Double = 1) {
        let sorted = chapters.sorted { $0.index < $1.index }
        self.chapters = sorted
        self.speaksChapterTitles = speaksChapterTitles
        self.skipsFrontMatter = skipsFrontMatter
        self.ttsPerDisplayUnit = ttsPerDisplayUnit.isFinite && ttsPerDisplayUnit > 0 ? ttsPerDisplayUnit : 1

        var lookup = Lookup()
        lookup.positions.reserveCapacity(sorted.count)
        for (position, chapter) in sorted.enumerated() where lookup.positions[chapter.index] == nil {
            lookup.positions[chapter.index] = position
        }
        // Back to front, a run of equal indices at a time: the next chapter has a greater
        // index and is listened to; its text is that of the first chapter with its index,
        // as `chapter(_:)` gives it.
        lookup.next = Array(repeating: nil, count: sorted.count)
        lookup.unitsAfter = Array(repeating: 0, count: sorted.count)
        var following: Int?
        var end = sorted.count
        while end > 0 {
            var start = end - 1
            while start > 0, sorted[start - 1].index == sorted[end - 1].index { start -= 1 }
            let after = following.map { next in
                let first = sorted[lookup.positions[sorted[next].index] ?? next]
                return Double(Self.spokenUnits(of: first, from: 0, speaksTitles: speaksChapterTitles)) + lookup.unitsAfter[next]
            } ?? 0
            for position in start..<end {
                lookup.next[position] = following
                lookup.unitsAfter[position] = after
            }
            if let listened = (start..<end).first(where: { !(skipsFrontMatter && sorted[$0].isFrontMatter) }) {
                following = listened
            }
            end = start
        }
        self.lookup = lookup
    }

    /// The chapter listening goes on with after `index` (`BookOutline.chapterToListen`).
    public func chapterToListen(after index: Int) -> Int? {
        if let position = lookup.positions[index] { return lookup.next[position].map { chapters[$0].index } }
        return chapters.first { $0.index > index && !(skipsFrontMatter && $0.isFrontMatter) }?.index
    }

    public func chapter(_ index: Int) -> Chapter? {
        lookup.positions[index].map { chapters[$0] }
    }

    /// Display units of `chapter` that are spoken from `offset` on: from the offset, or
    /// from after the heading when titles are not spoken.
    func spokenUnits(of chapter: Chapter, from offset: Int) -> Int {
        Self.spokenUnits(of: chapter, from: offset, speaksTitles: speaksChapterTitles)
    }

    private static func spokenUnits(of chapter: Chapter, from offset: Int, speaksTitles: Bool) -> Int {
        let from = min(max(offset, speaksTitles ? 0 : chapter.titleUTF16Length), chapter.utf16Length)
        return chapter.utf16Length - from
    }

    /// Estimated TTS characters from `start` to the end of the book in listening order.
    public func charactersToEnd(from start: TextPosition) -> Double {
        guard let position = lookup.positions[start.chapterIndex] else { return 0 }
        let first = Double(spokenUnits(of: chapters[position], from: start.utf16Offset))
        return (first + lookup.unitsAfter[position]) * ttsPerDisplayUnit
    }
}

/// The range of one download: `start..<end` in the book's text, with its estimated TTS
/// characters (design-3 §3.5, fast path).
public struct DownloadRange: Sendable, Hashable {
    public static let sliderMinimumHours = 0.5
    public static let sliderMaximumHours = 20.0
    public static let sliderStepHours = 0.5
    /// Typed values are rounded to this.
    public static let typedStepHours = 0.1

    public var start: TextPosition
    /// Exclusive.
    public var end: TextPosition
    /// Estimated TTS characters in `start..<end` (an `Int` only after the caps).
    public var ttsCharacters: Int
    /// The range runs to the end of the book.
    public var reachesEndOfBook: Bool

    public init(start: TextPosition, end: TextPosition, ttsCharacters: Int, reachesEndOfBook: Bool) {
        self.start = start
        self.end = end
        self.ttsCharacters = ttsCharacters
        self.reachesEndOfBook = reachesEndOfBook
    }

    // MARK: Hours

    /// Hours typed into the field, parsed with `locale`'s number format ("1,5" in a region
    /// with a decimal comma), spaces trimmed, rounded to 0.1 h. Any positive number is
    /// accepted with no upper limit; a number too large for `Double` reads as infinity,
    /// which means "more than the book". Nil for zero, a negative number, NaN or text that
    /// isn't a number: Download is disabled then.
    public static func typedHours(_ text: String, locale: Locale) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let value: Double
        if let parsed = try? Double(trimmed, format: .number.locale(locale)) {
            value = parsed
        } else if let plain = Double(trimmed) {
            value = plain
        } else if trimmed.allSatisfy({ $0.isASCII && $0.isWholeNumber }) {
            // Digits 0-9 only, too many for the parser: more than any book. Other numerals
            // ("½", "²", "二") are not a number of hours.
            value = .infinity
        } else {
            return nil
        }
        guard !value.isNaN, value > 0 else { return nil }
        guard value.isFinite else { return .infinity }
        // Tenths, divided last so 1.26 gives exactly 1.3.
        let rounded = (value * 10).rounded() / 10
        return rounded > 0 ? rounded : typedStepHours
    }

    /// Listening seconds a download gets: min(hours × 3600, the rest of the book), in
    /// `Double`. Nil `hours` is "Rest of Book"; infinity counts as more than the book. Nil
    /// for NaN, zero or a negative value.
    public static func effectiveSeconds(hours: Double?, restOfBookSeconds: Double) -> Double? {
        let rest = max(restOfBookSeconds.isFinite ? restOfBookSeconds : 0, 0)
        guard let hours else { return rest }
        guard !hours.isNaN, hours > 0 else { return nil }
        let requested = hours * 3600
        guard requested.isFinite else { return rest }
        return min(requested, rest)
    }

    /// The slider's upper bound in hours: min(20, the rest of the book rounded up to
    /// 0.5 h). Nil when that is 0.5 h or less: the slider is hidden, so no 0.5...0.5 range
    /// is ever built (design-3 §3.2).
    public static func sliderUpperBound(restOfBookSeconds: Double) -> Double? {
        guard restOfBookSeconds.isFinite, restOfBookSeconds > 0 else { return nil }
        let restHours = restOfBookSeconds / 3600
        let rounded = (restHours / sliderStepHours).rounded(.up) * sliderStepHours
        let upper = min(sliderMaximumHours, rounded)
        return upper > sliderMinimumHours ? upper : nil
    }

    /// A slider value on the 0.5 h grid within `sliderMinimumHours...upper`.
    public static func sliderHours(_ value: Double, upper: Double) -> Double {
        guard value.isFinite else { return value > 0 ? upper : sliderMinimumHours }
        let rounded = (value / sliderStepHours).rounded() * sliderStepHours
        return min(max(rounded, sliderMinimumHours), max(upper, sliderMinimumHours))
    }

    // MARK: The walk

    /// The range for `hours` (nil: the rest of the book) from `start`, by the fast path:
    /// wanted characters = min(hours × 3600, rest of book in seconds) × speed / pace, capped
    /// again at the rest of the book's characters before the conversion to `Int`, then
    /// walked forward through the chapters in listening order. The end lies inside a chapter
    /// at the estimated offset; `exactEnd` moves it to a sentence end. Nil for invalid
    /// hours, and when nothing is left from `start` ("Nothing Left to Download").
    public static func walk(
        from start: TextPosition, hours: Double?, book: DownloadBook, pace: DownloadPace
    ) -> DownloadRange? {
        guard let first = book.chapter(start.chapterIndex) else { return nil }
        let restCharacters = book.charactersToEnd(from: start)
        guard restCharacters > 0 else { return nil }
        let restSeconds = pace.listeningSeconds(forCharacters: restCharacters)
        guard let seconds = effectiveSeconds(hours: hours, restOfBookSeconds: restSeconds) else { return nil }
        var wanted = min(pace.characters(forListeningSeconds: seconds), restCharacters)
        guard wanted.isFinite, wanted > 0 else { return nil }
        let isWholeRest = hours == nil || wanted >= restCharacters * (1 - 1e-12)
        if isWholeRest { wanted = restCharacters }
        let characters = Int(wanted.rounded(.up))

        // Walk in display units.
        var remainingUnits = wanted / book.ttsPerDisplayUnit
        var chapter = first
        var offset = start.utf16Offset
        while true {
            let units = Double(book.spokenUnits(of: chapter, from: offset))
            let entry = chapter.utf16Length - Int(units)
            if remainingUnits <= units {
                let isLast = book.chapterToListen(after: chapter.index) == nil
                if isWholeRest || (isLast && remainingUnits >= units) {
                    return DownloadRange(
                        start: start, end: TextPosition(chapterIndex: chapter.index, utf16Offset: chapter.utf16Length),
                        ttsCharacters: characters, reachesEndOfBook: true)
                }
                let endOffset = min(entry + Int(remainingUnits.rounded(.up)), chapter.utf16Length)
                return DownloadRange(
                    start: start, end: TextPosition(chapterIndex: chapter.index, utf16Offset: endOffset),
                    ttsCharacters: characters, reachesEndOfBook: false)
            }
            remainingUnits -= units
            guard let next = book.chapterToListen(after: chapter.index), let following = book.chapter(next) else {
                return DownloadRange(
                    start: start, end: TextPosition(chapterIndex: chapter.index, utf16Offset: chapter.utf16Length),
                    ttsCharacters: characters, reachesEndOfBook: true)
            }
            chapter = following
            offset = 0
        }
    }

    /// One sentence of the end chapter, for the exact path: its range in the stored text
    /// (`TTSSentence.storedRange`, decision 121: a download's start, end and cursor are
    /// stored coordinates) and its TTS characters (0 for a skipped one, or a heading not spoken).
    public struct Sentence: Sendable, Hashable {
        public var utf16Range: Range<Int>
        public var ttsCharacters: Int

        public init(utf16Range: Range<Int>, ttsCharacters: Int) {
            self.utf16Range = utf16Range
            self.ttsCharacters = max(ttsCharacters, 0)
        }
    }

    /// The exact path (design-3 §3.5): only the end chapter is prepared. `wantedInChapter`
    /// is the TTS characters the range wants from `entryOffset` of this chapter on (the
    /// chapter's start, or the download's start when it starts here). The end moves to the
    /// first sentence end at or after that count, so a download never stops mid-sentence.
    /// Returns the end offset and the TTS characters counted up to it.
    public static func exactEnd(
        sentences: [Sentence], entryOffset: Int, wantedInChapter: Int
    ) -> (endOffset: Int, ttsCharacters: Int) {
        var counted = 0
        var lastEnd = entryOffset
        for sentence in sentences.sorted(by: { $0.utf16Range.lowerBound < $1.utf16Range.lowerBound })
        where sentence.utf16Range.upperBound > entryOffset {
            counted += sentence.ttsCharacters
            lastEnd = sentence.utf16Range.upperBound
            if counted >= wantedInChapter { return (lastEnd, counted) }
        }
        return (lastEnd, counted)
    }
}

/// Top-up (design-3 §4.2): keeps the promise in time once the voice's real durations are
/// known, without an open-ended range.
public enum DownloadTopUp {
    /// Stored listening time under this share of the request extends the range.
    public static let threshold = 0.98
    /// At most this many extensions, so a bad measurement can't loop.
    public static let maxSteps = 2

    public enum Decision: Sendable, Hashable {
        /// Finish the download.
        case finish
        /// Extend the end by about this many TTS characters and go on.
        case extend(characters: Int)
    }

    /// When the range is covered: finish, or extend by the shortfall at the pace the
    /// stored pieces actually had. Only for a requested duration (nil is the rest of the
    /// book), not at the end of the book, and while `topUps < maxSteps`.
    /// - `storedSeconds`: listening seconds of the download's pieces in the range (audio
    ///   seconds, which are at the speed).
    /// - `storedCharacters`: their TTS characters.
    /// - `restCharacters`: TTS characters left in the book after the current end; the
    ///   extension never passes it.
    public static func decision(
        requestedSeconds: Double?, storedSeconds: Double, storedCharacters: Int, topUps: Int,
        reachesEndOfBook: Bool, restCharacters: Int
    ) -> Decision {
        guard let requested = requestedSeconds, requested.isFinite, requested > 0, !reachesEndOfBook,
              topUps < maxSteps, restCharacters > 0, storedSeconds.isFinite,
              storedSeconds < requested * threshold else { return .finish }
        guard storedCharacters > 0, storedSeconds > 0 else { return .finish }
        let secondsPerCharacter = storedSeconds / Double(storedCharacters)
        let shortfall = requested - storedSeconds
        let extra = min(shortfall / secondsPerCharacter, Double(restCharacters))
        guard extra.isFinite, extra >= 1 else { return .finish }
        return .extend(characters: Int(extra.rounded(.up)))
    }
}
