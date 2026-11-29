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
///   the same text occurs more than once, the occurrence whose neighbours also match the
///   entry's neighbours in its piece wins, then the one at the entry's recorded range, then
///   the nearest.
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
            sentences.enumerated().map { ($1.sentence.range.lowerBound, $0) }, uniquingKeysWith: { first, _ in first })
        let own = pieces
            .filter { $0.chapterIndex == chapterIndex && $0.fingerprint == fingerprint }
            .map { $0.resplit(onto: sentences, sentenceAtOffset: sentenceAtOffset) ?? $0 }
        self.pieces = own

        var index: [SentenceHash: [Ref]] = [:]
        for (pieceIndex, piece) in own.enumerated() {
            for (entryIndex, entry) in piece.sentences.enumerated() {
                index[entry.hash, default: []].append(Ref(piece: pieceIndex, entry: entryIndex))
            }
        }

        // A match of sentence and entry lies on a line of matches when the next spoken
        // sentence matches the piece's next entry. `ahead` and `behind` count how far the
        // line through each match extends.
        let spoken = sentences.indices.filter { sentences[$0].hash != nil }
        var ahead = [[Ref: Int]](repeating: [:], count: spoken.count)
        for ordinal in spoken.indices.reversed() {
            guard let hash = sentences[spoken[ordinal]].hash, let refs = index[hash] else { continue }
            for ref in refs {
                let next = ordinal + 1 < spoken.count ? ahead[ordinal + 1][Ref(piece: ref.piece, entry: ref.entry + 1)] : nil
                ahead[ordinal][ref] = 1 + (next ?? 0)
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
        var claims: [Ref: Claim] = [:]
        var behind: [Ref: Int] = [:]
        for ordinal in spoken.indices {
            var current: [Ref: Int] = [:]
            let range = sentences[spoken[ordinal]].sentence.range
            for (ref, forward) in ahead[ordinal] {
                let back = 1 + (behind[Ref(piece: ref.piece, entry: ref.entry - 1)] ?? 0)
                current[ref] = back
                let recorded = own[ref.piece].sentences[ref.entry].utf16Range
                let claim = Claim(
                    ordinal: ordinal, length: forward + back - 1, exact: recorded == range,
                    distance: abs(recorded.lowerBound - range.lowerBound))
                if let best = claims[ref] {
                    let better = claim.length != best.length ? claim.length > best.length
                        : claim.exact != best.exact ? claim.exact
                        : claim.distance < best.distance
                    if !better { continue }
                }
                claims[ref] = claim
            }
            behind = current
        }

        var served = own.map { [Int?](repeating: nil, count: $0.sentences.count) }
        var servingRefs = [[Ref]](repeating: [], count: spoken.count)
        for pieceIndex in own.indices {
            for entryIndex in own[pieceIndex].sentences.indices {
                let ref = Ref(piece: pieceIndex, entry: entryIndex)
                guard let claim = claims[ref] else { continue }
                served[pieceIndex][entryIndex] = spoken[claim.ordinal]
                servingRefs[claim.ordinal].append(ref)
            }
        }
        self.served = served

        // Back to front, so each entry's run can extend the run of the piece's next entry
        // at the next spoken sentence.
        var preferred = [(ref: Ref, run: Int)?](repeating: nil, count: sentences.count)
        var runsAtNext: [Ref: Int] = [:]
        for ordinal in spoken.indices.reversed() {
            var runs: [Ref: Int] = [:]
            var best: (ref: Ref, run: Int)?
            for ref in servingRefs[ordinal] {
                let run = 1 + (runsAtNext[Ref(piece: ref.piece, entry: ref.entry + 1)] ?? 0)
                runs[ref] = run
                // Longest run first; then the earlier entry (closer to the piece start).
                if best == nil || run > best!.run || (run == best!.run && ref.entry < best!.ref.entry) {
                    best = (ref, run)
                }
            }
            preferred[spoken[ordinal]] = best
            runsAtNext = runs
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

    /// Stored audio seconds (1x) of one sentence: nil if it is not covered, 0 if it is skipped.
    public func duration(ofSentence sentenceIndex: Int) -> TimeInterval? {
        guard sentences.indices.contains(sentenceIndex) else { return nil }
        if sentences[sentenceIndex].isSkipped { return 0 }
        guard let hit = preferred[sentenceIndex] else { return nil }
        return pieces[hit.ref.piece].duration(ofEntry: hit.ref.entry)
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
    /// what it serves now less what it would serve afterwards.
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
            served[pieceIndex][entry] == nil ? total : total + pieces[pieceIndex].duration(ofEntry: entry)
        }
    }
}
