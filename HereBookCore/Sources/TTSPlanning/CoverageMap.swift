import CoreModel
import Foundation

/// Which sentences of one chapter have stored audio for one voice (PLAN 6.2).
///
/// Validity rule: stored audio is valid for a sentence iff it speaks the same TTS text. Where
/// the sentence sits in the chapter does not matter, so an edit earlier in the chapter that
/// only moves offsets invalidates nothing, and neither does how big the request was, what
/// its other sentences were or which app version made it.
///
/// - Each stored entry serves at most one sentence: the one with the same TTS-text hash. If
///   the same text occurs more than once, the occurrence whose neighbors also match the
///   entry's neighbors in its piece wins, then the one at the entry's recorded range, then
///   the nearest. Recorded ranges are in the chapter's STORED text (decision 121) and are
///   compared with `TTSSentence.storedRange`, so a text replacement elsewhere in the chapter,
///   which moves the shown text, leaves every recorded range exact.
/// - A piece made under another sentence split of the same text is re-described in today's
///   sentences first (`StoredPiece.resplit`).
/// - Overlapping pieces simply give a sentence more than one source.
///
/// Skipped sentences (empty TTS text) need no audio: they are neither covered nor holes.
public struct CoverageMap: Sendable {
    /// A covered sentence inside a stored piece.
    public struct Location: Sendable, Hashable {
        public let pieceID: StoredPiece.ID
        /// Index into the piece's `sentences` / `sentenceOffsets`.
        public let entryIndex: Int
        /// Consecutive spoken sentences, starting with this one, that the piece still covers
        /// in audio order.
        public let runLength: Int
    }

    public let chapterIndex: Int
    public let fingerprint: VoiceFingerprint
    public let sentences: [TTSSentence]
    /// The stored pieces of this chapter and voice; others passed to `init` are dropped.
    /// A piece made under another sentence split appears re-described (same id, same audio):
    /// `Location.entryIndex` refers to the entries here.
    public let pieces: [StoredPiece]

    private struct Ref: Hashable, Sendable {
        var piece: Int
        var entry: Int
    }

    /// Per piece and entry: the sentence it serves, or nil for audio nothing asks for.
    private let served: [[Int?]]
    /// Per piece and entry: its audio seconds (`StoredPiece.entryDurations(weights:)`).
    private let entryDurations: [[TimeInterval]]
    /// Per sentence: the preferred piece entry and its run length; nil if uncovered or skipped.
    private let preferred: [(ref: Ref, run: Int)?]

    public init(
        chapterIndex: Int,
        fingerprint: VoiceFingerprint,
        sentences: [TTSSentence],
        pieces: [StoredPiece]
    ) {
        self.chapterIndex = chapterIndex
        self.fingerprint = fingerprint
        self.sentences = sentences
        let sentenceAtOffset = Dictionary(
            sentences.enumerated().map { ($1.storedRange.lowerBound, $0) }, uniquingKeysWith: { first, _ in first })
        let own = pieces
            .filter { $0.chapterIndex == chapterIndex && $0.fingerprint == fingerprint }
            .map { $0.resplit(onto: sentences, sentenceAtOffset: sentenceAtOffset) ?? $0 }
        self.pieces = own
        // A piece without aligned offsets is shared out by what its sentences say (decision
        // 121: an entry's stored range no longer tells). An entry whose sentence is not in
        // the chapter any more keeps its stored length, as in a piece nothing matches.
        var characterCounts: [SentenceHash: Int]?
        entryDurations = own.map { piece in
            guard !piece.isAligned else { return piece.entryDurations() }
            let counts = characterCounts ?? Dictionary(
                sentences.compactMap { sentence in sentence.hash.map { ($0, sentence.characterCount) } },
                uniquingKeysWith: { first, _ in first })
            characterCounts = counts
            return piece.entryDurations(weights: piece.sentences.map { counts[$0.hash] ?? $0.utf16Range.count })
        }

        // Every entry of every piece gets a number, in piece and entry order, so that the
        // passes below keep their figures in flat arrays instead of a dictionary per
        // sentence (the map is built again after every piece stored in the chapter).
        var refs: [Ref] = []
        refs.reserveCapacity(own.reduce(0) { $0 + $1.sentences.count })
        var index: [SentenceHash: [Int]] = [:]
        for (pieceIndex, piece) in own.enumerated() {
            for (entryIndex, entry) in piece.sentences.enumerated() {
                index[entry.hash, default: []].append(refs.count)
                refs.append(Ref(piece: pieceIndex, entry: entryIndex))
            }
        }
        /// The piece's next entry, if it has one.
        func following(_ id: Int) -> Int? {
            id + 1 < refs.count && refs[id + 1].piece == refs[id].piece ? id + 1 : nil
        }
        func preceding(_ id: Int) -> Int? {
            id > 0 && refs[id - 1].piece == refs[id].piece ? id - 1 : nil
        }

        // A match of sentence and entry lies on a line of matches when the next spoken
        // sentence matches the piece's next entry. `ahead` and `behind` count how far the
        // line through each match extends. The matches of spoken sentence `ordinal` are the
        // entries with its hash, ascending; `ahead[matchStart[ordinal] + k]` is the k-th's.
        let spoken = sentences.indices.filter { sentences[$0].hash != nil }
        let matches = spoken.map { sentences[$0].hash.flatMap { index[$0] } ?? [] }
        var matchStart = [0]
        matchStart.reserveCapacity(spoken.count + 1)
        for entries in matches { matchStart.append(matchStart[matchStart.count - 1] + entries.count) }
        // Per entry: the line's length through it at the sentence it last matched.
        var lastValue = [Int](repeating: 0, count: refs.count)
        var lastOrdinal = [Int](repeating: Int.min, count: refs.count)
        var ahead = [Int](repeating: 0, count: matchStart[spoken.count])
        for ordinal in spoken.indices.reversed() {
            // Ascending, so the piece's next entry is read before this sentence overwrites it.
            for (k, id) in matches[ordinal].enumerated() {
                let next = following(id).flatMap { lastOrdinal[$0] == ordinal + 1 ? lastValue[$0] : nil } ?? 0
                ahead[matchStart[ordinal] + k] = 1 + next
                lastValue[id] = 1 + next
                lastOrdinal[id] = ordinal
            }
        }

        // Each entry goes to the sentence on its longest line; then the one at its recorded
        // range, the nearest, the earliest.
        struct Claim {
            var ordinal: Int
            var length: Int
            var exact: Bool
            var distance: Int
        }
        var claims = [Claim?](repeating: nil, count: refs.count)
        lastOrdinal = [Int](repeating: Int.min, count: refs.count)
        for ordinal in spoken.indices {
            let range = sentences[spoken[ordinal]].storedRange
            // Descending, so the piece's previous entry is read before this sentence
            // overwrites it.
            for k in matches[ordinal].indices.reversed() {
                let id = matches[ordinal][k]
                let back = 1 + (preceding(id).flatMap { lastOrdinal[$0] == ordinal - 1 ? lastValue[$0] : nil } ?? 0)
                lastValue[id] = back
                lastOrdinal[id] = ordinal
                let recorded = own[refs[id].piece].sentences[refs[id].entry].utf16Range
                let claim = Claim(
                    ordinal: ordinal, length: ahead[matchStart[ordinal] + k] + back - 1, exact: recorded == range,
                    distance: abs(recorded.lowerBound - range.lowerBound))
                if let best = claims[id] {
                    let better = claim.length != best.length ? claim.length > best.length
                        : claim.exact != best.exact ? claim.exact
                        : claim.distance < best.distance
                    if !better { continue }
                }
                claims[id] = claim
            }
        }

        // The entries serving each spoken sentence, in entry order.
        var served = own.map { [Int?](repeating: nil, count: $0.sentences.count) }
        var servingStart = [Int](repeating: 0, count: spoken.count + 1)
        for claim in claims { if let claim { servingStart[claim.ordinal + 1] += 1 } }
        for ordinal in spoken.indices { servingStart[ordinal + 1] += servingStart[ordinal] }
        var serving = [Int](repeating: 0, count: servingStart[spoken.count])
        var fill = servingStart
        for (id, claim) in claims.enumerated() {
            guard let claim else { continue }
            served[refs[id].piece][refs[id].entry] = spoken[claim.ordinal]
            serving[fill[claim.ordinal]] = id
            fill[claim.ordinal] += 1
        }
        self.served = served

        // Back to front, so each entry's run can extend the run of the piece's next entry
        // at the next spoken sentence.
        var preferred = [(ref: Ref, run: Int)?](repeating: nil, count: sentences.count)
        var runs = [Int](repeating: 0, count: refs.count)
        for ordinal in spoken.indices.reversed() {
            var best: (id: Int, run: Int)?
            for id in serving[servingStart[ordinal]..<servingStart[ordinal + 1]] {
                let next = following(id).flatMap { claims[$0]?.ordinal == ordinal + 1 ? runs[$0] : nil } ?? 0
                runs[id] = 1 + next
                // Longest run first; then the earlier entry (closer to the piece start).
                if let current = best, runs[id] < current.run || (runs[id] == current.run && refs[id].entry >= refs[current.id].entry) {
                    continue
                }
                best = (id, runs[id])
            }
            preferred[spoken[ordinal]] = best.map { (refs[$0.id], $0.run) }
        }
        self.preferred = preferred
    }

    // MARK: - Lookup

    public func isCovered(_ sentenceIndex: Int) -> Bool {
        preferred.indices.contains(sentenceIndex) && preferred[sentenceIndex] != nil
    }

    /// Where to play sentence `sentenceIndex` from. When several pieces cover it, the one that
    /// keeps going longest from here is chosen (ties: the earlier entry, then the earlier piece),
    /// so consecutive sentences keep resolving to the same piece.
    public func location(covering sentenceIndex: Int) -> Location? {
        guard preferred.indices.contains(sentenceIndex), let hit = preferred[sentenceIndex] else { return nil }
        return Location(pieceID: pieces[hit.ref.piece].id, entryIndex: hit.ref.entry, runLength: hit.run)
    }

    public func piece(covering sentenceIndex: Int) -> StoredPiece? {
        guard preferred.indices.contains(sentenceIndex), let hit = preferred[sentenceIndex] else { return nil }
        return pieces[hit.ref.piece]
    }

    /// Audio seconds (1x) of every entry of piece `id` of `pieces`, as this map counts them:
    /// from the piece's offsets once aligned, else its duration shared out by what each
    /// entry's sentence says (decision 121, `StoredPiece.entryDurations(weights:)`). Whoever
    /// lays the piece out for playback takes them from here, so that both agree. Nil for a
    /// piece that is not the map's.
    public func entryDurations(ofPiece id: UUID) -> [TimeInterval]? {
        pieces.firstIndex { $0.id == id }.map { entryDurations[$0] }
    }

    /// Stored audio seconds (1x) of one sentence: nil if it is not covered, 0 if it is skipped.
    public func duration(ofSentence sentenceIndex: Int) -> TimeInterval? {
        guard sentences.indices.contains(sentenceIndex) else { return nil }
        if sentences[sentenceIndex].isSkipped { return 0 }
        guard let hit = preferred[sentenceIndex] else { return nil }
        return entryDurations[hit.ref.piece][hit.ref.entry]
    }

    /// Maximal runs of sentences that still need audio inside `sentenceRange`. A run starts and
    /// ends at an uncovered spoken sentence; skipped sentences in between ride along.
    public func holes(in sentenceRange: Range<Int>) -> [Range<Int>] {
        let range = sentenceRange.clamped(to: 0..<sentences.count)
        var holes: [Range<Int>] = []
        var start: Int?
        var end = 0
        for sentenceIndex in range {
            if sentences[sentenceIndex].isSkipped { continue }
            if preferred[sentenceIndex] == nil {
                if start == nil { start = sentenceIndex }
                end = sentenceIndex + 1
            } else if let open = start {
                holes.append(open..<end)
                start = nil
            }
        }
        if let open = start { holes.append(open..<end) }
        return holes
    }

    /// Holes that no request in flight is already fetching (PLAN 6.7 rule 5: a range that is
    /// in flight counts as covered for every planner — playback, far-ahead and buffering jobs —
    /// so two planners never target the same hole).
    ///
    /// `inFlight`: sentence ranges of this chapter and voice that have been sent and not
    /// settled, from any planner. A run starts and ends at a spoken sentence that is neither
    /// stored nor in flight; skipped sentences in between ride along.
    public func holes(in sentenceRange: Range<Int>, inFlight: [Range<Int>]) -> [Range<Int>] {
        guard !inFlight.isEmpty else { return holes(in: sentenceRange) }
        let range = sentenceRange.clamped(to: 0..<sentences.count)
        let flying = inFlightMask(inFlight)
        var holes: [Range<Int>] = []
        var start: Int?
        var end = 0
        for sentenceIndex in range {
            if sentences[sentenceIndex].isSkipped { continue }
            if preferred[sentenceIndex] == nil, !flying[sentenceIndex] {
                if start == nil { start = sentenceIndex }
                end = sentenceIndex + 1
            } else if let open = start {
                holes.append(open..<end)
                start = nil
            }
        }
        if let open = start { holes.append(open..<end) }
        return holes
    }

    /// The first hole of `holes(in:inFlight:)`, found without walking the rest of the range.
    /// With `maxCharacters` the hole is cut off after the first sentence that takes it above
    /// that many characters: enough to plan one piece of that size, and no more.
    public func firstHole(
        in sentenceRange: Range<Int>, inFlight: [Range<Int>] = [], maxCharacters: Int? = nil
    ) -> Range<Int>? {
        let range = sentenceRange.clamped(to: 0..<sentences.count)
        var start: Int?
        var end = 0
        var characters = 0
        for sentenceIndex in range {
            if sentences[sentenceIndex].isSkipped { continue }
            guard needsRequest(sentenceIndex, inFlight: inFlight) else {
                if start != nil { break }
                continue
            }
            if start == nil { start = sentenceIndex }
            end = sentenceIndex + 1
            characters += sentences[sentenceIndex].characterCount
            if let maxCharacters, characters > maxCharacters { break }
        }
        return start.map { $0..<end }
    }

    /// True when sentence `sentenceIndex` is spoken and neither stored nor in flight: a planner
    /// may request it.
    public func needsRequest(_ sentenceIndex: Int, inFlight: [Range<Int>] = []) -> Bool {
        guard sentences.indices.contains(sentenceIndex), !sentences[sentenceIndex].isSkipped,
              preferred[sentenceIndex] == nil else { return false }
        return !inFlight.contains { $0.contains(sentenceIndex) }
    }

    private func inFlightMask(_ inFlight: [Range<Int>]) -> [Bool] {
        var mask = [Bool](repeating: false, count: sentences.count)
        for range in inFlight {
            for index in range.clamped(to: 0..<sentences.count) { mask[index] = true }
        }
        return mask
    }

    /// Seconds of stored audio (1x) from the start of sentence `sentenceIndex` up to the first
    /// sentence that still needs synthesis.
    public func coveredDuration(from sentenceIndex: Int) -> TimeInterval {
        var total: TimeInterval = 0
        var cursor = max(sentenceIndex, 0)
        while cursor < sentences.count, let duration = duration(ofSentence: cursor) {
            total += duration
            cursor += 1
        }
        return total
    }

    // MARK: - Rule changes

    /// Pieces that serve at least one sentence now and would serve none if the chapter had
    /// `newSentences` (its sentences after a rule change: new ranges, new TTS text). These
    /// would become dead files.
    public func invalidated(by newSentences: [TTSSentence]) -> [StoredPiece.ID] {
        let after = CoverageMap(chapterIndex: chapterIndex, fingerprint: fingerprint, sentences: newSentences, pieces: pieces)
        let stillServing = Set(after.pieces.indices.filter { after.isServing($0) }.map { after.pieces[$0].id })
        return pieces.indices.filter { isServing($0) && !stillServing.contains(pieces[$0].id) }.map { pieces[$0].id }
    }

    /// Seconds of stored audio (1x) that stop being usable under `newSentences`: per piece,
    /// what it serves now less what it would serve afterward.
    public func invalidatedDuration(by newSentences: [TTSSentence]) -> TimeInterval {
        let after = CoverageMap(chapterIndex: chapterIndex, fingerprint: fingerprint, sentences: newSentences, pieces: pieces)
        var remaining: [StoredPiece.ID: TimeInterval] = [:]
        for index in after.pieces.indices { remaining[after.pieces[index].id] = after.servingDuration(index) }
        return pieces.indices.reduce(0) { total, index in
            total + max(0, servingDuration(index) - (remaining[pieces[index].id] ?? 0))
        }
    }

    /// Pieces of this chapter and voice that no longer serve any sentence.
    public var orphanedPieceIDs: [StoredPiece.ID] {
        pieces.indices.filter { !isServing($0) }.map { pieces[$0].id }
    }

    private func isServing(_ pieceIndex: Int) -> Bool {
        served[pieceIndex].contains { $0 != nil }
    }

    private func servingDuration(_ pieceIndex: Int) -> TimeInterval {
        served[pieceIndex].indices.reduce(0) { total, entry in
            served[pieceIndex][entry] == nil ? total : total + entryDurations[pieceIndex][entry]
        }
    }
}
