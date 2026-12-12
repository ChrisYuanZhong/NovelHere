import CoreModel
import Foundation

/// How long a synthesis request is expected to take, as a linear function of its size.
public struct LatencyModel: Sendable, Codable, Hashable {
    /// Seconds every request costs (connection, queueing, first byte).
    public var fixed: TimeInterval
    /// Extra seconds per character of TTS text.
    public var perCharacter: TimeInterval

    /// The defaults are the planning figure measured in docs/spikes/azure-measurements.md
    /// (PLAN 6): 0.5 s + 10 ms per character (80 characters ≈ 1.3 s, 300 ≈ 3.5 s, 1,000 ≈
    /// 10.5 s). The spike saw about 0.2 s + 8.5 ms per character from a Mac on a fast link;
    /// the planning figure covers every observation.
    public init(
        fixed: TimeInterval = SynthesisSeeds.latencyFixedSeconds,
        perCharacter: TimeInterval = SynthesisSeeds.latencyPerCharacterSeconds
    ) {
        self.fixed = max(fixed, 0)
        self.perCharacter = max(perCharacter, 0)
    }

    /// The planning figure for the finish fit; the scheduler uses it as it is (only the first
    /// byte is measured per config, `SynthesisScheduler.firstByteEstimate`).
    public static let seed = LatencyModel()

    /// Seconds from sending a request of `characters` characters to having all its audio.
    public func expectedFinish(characters: Int) -> TimeInterval {
        fixed + perCharacter * Double(max(characters, 0))
    }

    /// The largest request expected to finish within `seconds`; 0 if not even an empty one does.
    public func maxCharacters(within seconds: TimeInterval) -> Int {
        let budget = seconds - fixed
        guard budget >= 0 else { return 0 }
        guard perCharacter > 0 else { return Int.max }
        let estimate = (budget / perCharacter).rounded(.down)
        guard estimate < Double(Int.max) else { return Int.max }
        var characters = Int(estimate)
        // The division may round up by one.
        while characters > 0, expectedFinish(characters: characters) > seconds { characters -= 1 }
        return characters
    }
}

/// How much audio a request is expected to return, as a linear function of its size. Used
/// for audio that is not stored yet (requests in flight) and in simulations.
public struct AudioLengthModel: Sendable, Codable, Hashable {
    /// Audio seconds at 1x per character of TTS text.
    public var perCharacter: TimeInterval
    /// Audio seconds every request adds (lead-in and trailing silence).
    public var perRequest: TimeInterval

    /// Defaults are the figures measured in docs/spikes/azure-measurements.md: 0.200 s per
    /// character plus about 0.84 s per request. Callers replace them with the voice's own.
    public init(
        perCharacter: TimeInterval = SynthesisSeeds.audioSecondsPerCharacter,
        perRequest: TimeInterval = SynthesisSeeds.audioSecondsPerRequest
    ) {
        self.perCharacter = perCharacter > 0 ? perCharacter : SynthesisSeeds.audioSecondsPerCharacter
        self.perRequest = max(perRequest, 0)
    }

    public static let seed = AudioLengthModel()

    /// Audio seconds at 1x of one request of `characters` characters.
    public func expectedDuration(characters: Int) -> TimeInterval {
        perRequest + perCharacter * Double(max(characters, 0))
    }
}

/// One planned synthesis request: consecutive whole sentences of one chapter.
public struct PlannedPiece: Sendable, Hashable {
    /// Indices into the chapter's sentence list. May include skipped sentences.
    public let sentenceRange: Range<Int>
    /// From the first to the last sentence of `sentenceRange`, in the chapter's STORED text
    /// (`TTSSentence.storedRange`, decision 121): it is persisted with the audio and compared
    /// with positions and download ranges, which are stored coordinates too.
    public let utf16Range: Range<Int>
    /// Sum of the spoken sentences' `characterCount`.
    public let characterCount: Int
    /// The size limit this piece was planned under (below the request size inside a ramp).
    public let sizeLimit: Int
    /// What to synthesize: the spoken sentences' TTS text in order. Paragraphs are separated by
    /// "\n"; no punctuation is added.
    public let ttsText: String
    /// The spoken sentences, ready for `StoredPiece.sentences`: their stored ranges.
    public let sentences: [StoredPiece.SentenceEntry]
}

public enum PlanningMode: Sendable, Hashable {
    /// Pieces of up to the request size.
    case steady
    /// Like `steady` with a smaller limit: the first pieces after a seek or cold start, the
    /// recovery ladder, the size ceiling, careful and strict mode (PLAN 6.2, 6.7).
    case capped(maxCharacters: Int)
}

/// Turns holes of a chapter into synthesis requests (PLAN 6.2). Pure and deterministic.
///
/// For every mode: pieces are in order, contiguous, made of whole sentences, and together cover
/// exactly the hole (nothing at all if the hole has no spoken sentence). Every piece has at
/// least one spoken sentence. Skipped sentences ride along without counting: those at the start
/// of the hole go with the first piece, the others with the piece before them.
public struct PiecePlanner: Sendable {
    /// The sizes a piece may be planned at: any provider's setting.
    public static let requestSizeRange = RequestSize.largestRange
    public static let defaultRequestSize = RequestSize.defaultCharacters
    /// A piece that is at least this full ends at the last paragraph boundary it reached.
    public static let paragraphPreferenceFill = 0.4
    /// Seconds a piece must be expected to arrive before the audio queued in front of it
    /// runs out (PLAN 6.2).
    public static let arrivalMargin: TimeInterval = SeekBuyingDefaults.arrivalMarginSeconds
    /// PLAN 6.7 rule 3: the largest first piece after trouble.
    public static let smallPieceCharacters = RequestSize.smallPieceCharacters
    /// The most text a piece ever sends, counted as OpenAI counts `input` (Unicode scalars,
    /// with the "\n" or " " between sentences): the largest request size any provider
    /// takes, OpenAI's 4,096-character input limit. The request size counts characters
    /// without the joints, so a piece near 4,096 of short sentences would go over it.
    public static let maxSentCharacters = RequestSize.largestRange.upperBound

    public let sentences: [TTSSentence]
    public let requestSize: Int
    /// Audio seconds per character at 1x, for estimating how long a planned piece will play.
    public let secondsPerCharacter: Double

    /// `requestSize` is clamped to `requestSizeRange`.
    public init(
        sentences: [TTSSentence],
        requestSize: Int = PiecePlanner.defaultRequestSize,
        secondsPerCharacter: Double = BufferPolicy.defaultSecondsPerCharacter
    ) {
        self.sentences = sentences
        self.requestSize = RequestSize.clamped(requestSize, to: RequestSize.largestRange)
        self.secondsPerCharacter = secondsPerCharacter > 0 ? secondsPerCharacter : BufferPolicy.defaultSecondsPerCharacter
    }

    /// Plans the requests for `hole` (sentence indices, clamped to the chapter).
    ///
    /// Size rule: a piece takes sentences while their character counts fit the limit; a single
    /// sentence above the limit is a piece of its own. Sentences are never cut, and the splitter
    /// allows them up to 150 UTF-16 units, so a limit below that (the setting goes down to 50,
    /// the caps of PLAN 6.7 to 80) is exceeded by such a sentence. When the piece stops because
    /// the next sentence does not fit and that would cut a paragraph, it ends instead at the
    /// last paragraph boundary at which it was at least 40% full.
    ///
    /// The caller decides how much of the result to send. After a seek or cold start that is
    /// one piece at a time (`AheadPlanner`, PLAN 6.2); the rest of the hole is planned again
    /// when it is wanted.
    public func plan(hole: Range<Int>, mode: PlanningMode = .steady) -> [PlannedPiece] {
        let hole = hole.clamped(to: 0..<sentences.count)
        let limit: Int
        switch mode {
        case .steady:
            limit = requestSize
        case .capped(let maxCharacters):
            limit = min(max(maxCharacters, 1), requestSize)
        }
        var pieces: [PlannedPiece] = []
        var start = hole.lowerBound
        while start < hole.upperBound {
            guard let end = pieceEnd(from: start, in: hole, limit: limit) else { break }
            pieces.append(makePiece(start..<end, sizeLimit: limit))
            start = end
        }
        return pieces
    }

    /// The first piece of `hole` under `maxCharacters`, or nil when the hole has no spoken
    /// sentence. Same rules as `plan(hole:mode:)`, without planning the rest.
    ///
    /// - `prefersParagraphEnd: false` fills the piece as far as whole sentences allow instead
    ///   of stopping early at a paragraph boundary: for the first piece after a seek, which is
    ///   meant to be worth a certain listening time.
    /// - `minimumCharacters`: when whole sentences under `maxCharacters` hold fewer characters
    ///   than this (a short sentence in front of a long one), the next sentence is taken as
    ///   well although the piece then exceeds `maxCharacters`. Used for the first piece after
    ///   a seek, so that audio does not run out before a second request can arrive; one
    ///   request for both sentences also counts less markup than two.
    /// - `hardLimit`: a size the piece does not exceed for `minimumCharacters`' sake (the
    ///   caller's caps). The request size always is one.
    public func firstPiece(
        in hole: Range<Int>,
        maxCharacters: Int,
        prefersParagraphEnd: Bool = true,
        minimumCharacters: Int = 0,
        hardLimit: Int? = nil
    ) -> PlannedPiece? {
        let hole = hole.clamped(to: 0..<sentences.count)
        let limit = min(max(maxCharacters, 1), requestSize)
        guard !hole.isEmpty,
              var end = pieceEnd(from: hole.lowerBound, in: hole, limit: limit, prefersParagraphEnd: prefersParagraphEnd)
        else { return nil }
        if minimumCharacters > 0 {
            let ceiling = min(hardLimit ?? requestSize, requestSize)
            let taken = sentences[hole.lowerBound..<end].filter { !$0.isSkipped }
            var count = taken.reduce(0) { $0 + $1.characterCount }
            var sent = taken.reduce(0) { $0 + $1.sentCharacters } + max(0, taken.count - 1)
            while count < minimumCharacters,
                  let next = (end..<hole.upperBound).first(where: { !sentences[$0].isSkipped }),
                  count + sentences[next].characterCount <= ceiling,
                  sent + 1 + sentences[next].sentCharacters <= Self.maxSentCharacters {
                count += sentences[next].characterCount
                sent += 1 + sentences[next].sentCharacters
                end = next + 1
                while end < hole.upperBound, sentences[end].isSkipped { end += 1 }
            }
        }
        return makePiece(hole.lowerBound..<end, sizeLimit: limit)
    }

    // MARK: - Building pieces

    /// End (exclusive sentence index) of the piece starting at `start`, or nil if no spoken
    /// sentence is left in the hole.
    func pieceEnd(from start: Int, in hole: Range<Int>, limit: Int, prefersParagraphEnd: Bool = true) -> Int? {
        var count = 0
        var sent = 0                // the text makePiece will send, joints included (`maxSentCharacters`)
        var end: Int?               // just past the last spoken sentence taken
        var paragraphCut: Int?      // `end` at the last paragraph boundary reached when full enough
        var paragraph = 0
        var cursor = start
        var cutsParagraph = false   // stopped by the limit, in the middle of a paragraph
        while cursor < hole.upperBound {
            let sentence = sentences[cursor]
            if !sentence.isSkipped {
                if let taken = end {
                    let startsParagraph = sentence.sentence.paragraphIndex != paragraph
                    if count + sentence.characterCount > limit
                        || sent + 1 + sentence.sentCharacters > Self.maxSentCharacters {
                        cutsParagraph = !startsParagraph
                        break
                    }
                    if startsParagraph, Double(count) >= Self.paragraphPreferenceFill * Double(limit) {
                        paragraphCut = taken
                    }
                }
                sent += (end == nil ? 0 : 1) + sentence.sentCharacters
                count += sentence.characterCount
                paragraph = sentence.sentence.paragraphIndex
                end = cursor + 1
            }
            cursor += 1
        }
        guard var result = end else { return nil }
        if prefersParagraphEnd, cutsParagraph, let cut = paragraphCut { result = cut }
        while result < hole.upperBound, sentences[result].isSkipped { result += 1 }
        return result
    }

    func makePiece(_ range: Range<Int>, sizeLimit: Int) -> PlannedPiece {
        var text = ""
        var count = 0
        var entries: [StoredPiece.SentenceEntry] = []
        var previous: TTSSentence?
        for sentence in sentences[range] {
            guard let hash = sentence.hash else { continue }
            if let previous {
                if previous.sentence.paragraphIndex != sentence.sentence.paragraphIndex {
                    text += "\n"
                } else if Self.needsSpace(between: previous.ttsText, and: sentence.ttsText) {
                    text += " "
                }
            }
            text += sentence.ttsText
            count += sentence.characterCount
            entries.append(StoredPiece.SentenceEntry(utf16Range: sentence.storedRange, hash: hash))
            previous = sentence
        }
        return PlannedPiece(
            sentenceRange: range,
            // Stored ranges are in order at both bounds, so this is never inverted.
            utf16Range: sentences[range.lowerBound].storedRange.lowerBound
                ..< sentences[range.upperBound - 1].storedRange.upperBound,
            characterCount: count,
            sizeLimit: sizeLimit,
            ttsText: text,
            sentences: entries
        )
    }

    /// TTS text is trimmed, so two sentences of a space-delimited script would otherwise run
    /// together ("world.Next"). A space is put back unless a CJK or full-width character is on
    /// either side of the joint, or both sides are general punctuation (”“).
    static func needsSpace(between first: String, and second: String) -> Bool {
        guard let last = first.unicodeScalars.last?.value,
              let next = second.unicodeScalars.first?.value else { return false }
        func isWide(_ value: UInt32) -> Bool { value >= 0x2E80 }
        func isNeutral(_ value: UInt32) -> Bool { (0x2000...0x206F).contains(value) }
        if isWide(last) || isWide(next) { return false }
        return !(isNeutral(last) && isNeutral(next))
    }
}

extension TTSSentence {
    /// The sentence's text as a request counts it: Unicode scalars (`PiecePlanner.maxSentCharacters`).
    var sentCharacters: Int { ttsText.unicodeScalars.count }
}
