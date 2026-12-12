import CoreModel
import CryptoKit
import Foundation

/// One stored audio file: the result of one synthesis request (PLAN 6.2, 11).
public struct StoredPiece: Codable, Sendable, Hashable, Identifiable {
    /// A spoken sentence inside a piece. Skipped sentences have no entry.
    public struct SentenceEntry: Codable, Sendable, Hashable {
        /// The sentence's range in the chapter's display text when the piece was made.
        public var utf16Range: Range<Int>
        public var hash: SentenceHash

        public init(utf16Range: Range<Int>, hash: SentenceHash) {
            self.utf16Range = utf16Range
            self.hash = hash
        }
    }

    /// Where a sentence starts in the piece's audio (PLAN 6.4).
    public struct SentenceOffset: Codable, Sendable, Hashable {
        /// Seconds from the start of the piece, at 1x.
        public var time: TimeInterval
        /// 0...1; a high-confidence offset (`SentenceTiming.entryConfidence`) lies in a
        /// detected silence. Audio is entered there, and in a stored piece also at a
        /// low-confidence estimate where no unit would otherwise last more than two
        /// sentences (PLAN 6.4 rule 3, decision 81).
        public var confidence: Double

        public init(time: TimeInterval, confidence: Double) {
            self.time = time
            self.confidence = confidence
        }
    }

    public var id: UUID
    public var bookID: String
    public var chapterIndex: Int
    /// From the first to the last sentence the piece was planned for.
    public var utf16Range: Range<Int>
    /// Spoken sentences in audio order.
    public var sentences: [SentenceEntry]
    public var fingerprint: VoiceFingerprint
    /// Seconds of audio at 1x.
    public var duration: TimeInterval
    /// One per entry of `sentences`; nil until the piece has been aligned.
    public var sentenceOffsets: [SentenceOffset]?
    public var byteCount: Int
    public var isPinned: Bool
    public var createdAt: Date
    public var lastPlayed: Date?

    public init(
        id: UUID = UUID(),
        bookID: String,
        chapterIndex: Int,
        utf16Range: Range<Int>,
        sentences: [SentenceEntry],
        fingerprint: VoiceFingerprint,
        duration: TimeInterval,
        sentenceOffsets: [SentenceOffset]? = nil,
        byteCount: Int,
        isPinned: Bool = false,
        createdAt: Date,
        lastPlayed: Date? = nil
    ) {
        self.id = id
        self.bookID = bookID
        self.chapterIndex = chapterIndex
        self.utf16Range = utf16Range
        self.sentences = sentences
        self.fingerprint = fingerprint
        self.duration = duration
        self.sentenceOffsets = sentenceOffsets
        self.byteCount = byteCount
        self.isPinned = isPinned
        self.createdAt = createdAt
        self.lastPlayed = lastPlayed
    }

    /// Recency used by the size cap: when it was last played, or made if never played.
    public var lastUsed: Date { lastPlayed ?? createdAt }

    /// Audio seconds (1x) of entry `index`: from the stored offsets once aligned, otherwise
    /// the piece duration shared out by sentence length. For every entry, use
    /// `entryDurations()`: without offsets this sums the piece's lengths on each call.
    public func duration(ofEntry index: Int) -> TimeInterval {
        guard sentences.indices.contains(index) else { return 0 }
        if let offsets = alignedOffsets { return Self.duration(ofEntry: index, offsets: offsets, pieceDuration: duration) }
        return Self.duration(ofEntry: index, of: sentences, totalLength: totalUTF16Length, pieceDuration: duration)
    }

    /// `duration(ofEntry:)` of every entry, in one pass.
    public func entryDurations() -> [TimeInterval] {
        if let offsets = alignedOffsets {
            return offsets.indices.map { Self.duration(ofEntry: $0, offsets: offsets, pieceDuration: duration) }
        }
        let total = totalUTF16Length
        return sentences.indices.map { Self.duration(ofEntry: $0, of: sentences, totalLength: total, pieceDuration: duration) }
    }

    private var alignedOffsets: [SentenceOffset]? {
        sentenceOffsets.flatMap { $0.count == sentences.count ? $0 : nil }
    }

    private var totalUTF16Length: Int { sentences.reduce(0) { $0 + $1.utf16Range.count } }

    private static func duration(ofEntry index: Int, offsets: [SentenceOffset], pieceDuration: TimeInterval) -> TimeInterval {
        let end = index + 1 < offsets.count ? offsets[index + 1].time : pieceDuration
        return max(0, end - offsets[index].time)
    }

    private static func duration(
        ofEntry index: Int, of sentences: [SentenceEntry], totalLength: Int, pieceDuration: TimeInterval
    ) -> TimeInterval {
        guard totalLength > 0 else { return pieceDuration / Double(sentences.count) }
        return pieceDuration * Double(sentences[index].utf16Range.count) / Double(totalLength)
    }
}

// MARK: - Another sentence split

extension StoredPiece {
    /// The same audio described in `sentences`, for a piece that was made when the same text
    /// was split into sentences differently (PLAN 6.2: a splitter change invalidates nothing).
    ///
    /// Works on stretches where old and new boundaries start and end at the same offsets and
    /// the TTS text is provably the same: the old hashes are found again in the new sentences'
    /// joined text. Everything else is left as it was. A new boundary that has no stored
    /// audio offset gets an interpolated one with confidence 0: no detected silence, so it
    /// merges with its neighbor into one skip unit, and is entered only where that unit
    /// would otherwise last more than two sentences (PLAN 6.4 rule 3). Nil when there is
    /// nothing to re-describe.
    public func resplit(onto sentences: [TTSSentence]) -> StoredPiece? {
        let sentenceAtOffset = Dictionary(
            sentences.enumerated().map { ($1.sentence.range.lowerBound, $0) }, uniquingKeysWith: { first, _ in first })
        return resplit(onto: sentences, sentenceAtOffset: sentenceAtOffset)
    }

    /// `sentenceAtOffset`: index of the sentence starting at each UTF-16 offset.
    func resplit(onto newSentences: [TTSSentence], sentenceAtOffset: [Int: Int]) -> StoredPiece? {
        let old = sentences
        let oldOffsets = sentenceOffsets.flatMap { $0.count == old.count ? $0 : nil }
        var entries: [SentenceEntry] = []
        var offsets: [SentenceOffset] = []
        var changed = false
        var cursor = 0
        while cursor < old.count {
            guard let group = Self.regroup(old, from: cursor, newSentences, sentenceAtOffset) else {
                entries.append(old[cursor])
                if let oldOffsets { offsets.append(oldOffsets[cursor]) }
                cursor += 1
                continue
            }
            let lower = old[cursor].utf16Range.lowerBound
            let upper = old[group.lastOld].utf16Range.upperBound
            for index in group.spoken {
                let sentence = newSentences[index]
                guard let hash = sentence.hash else { continue }
                entries.append(SentenceEntry(utf16Range: sentence.sentence.range, hash: hash))
                guard let oldOffsets else { continue }
                let start = sentence.sentence.range.lowerBound
                if let same = (cursor...group.lastOld).first(where: { old[$0].utf16Range.lowerBound == start }) {
                    offsets.append(oldOffsets[same])
                } else {
                    let from = oldOffsets[cursor].time
                    let to = group.lastOld + 1 < old.count ? oldOffsets[group.lastOld + 1].time : duration
                    let fraction = Double(start - lower) / Double(max(upper - lower, 1))
                    offsets.append(SentenceOffset(time: from + (to - from) * fraction, confidence: 0))
                }
            }
            changed = true
            cursor = group.lastOld + 1
        }
        guard changed else { return nil }
        var copy = self
        copy.sentences = entries
        copy.sentenceOffsets = oldOffsets == nil ? nil : offsets
        return copy
    }

    /// The smallest stretch starting at entry `first` that old entries and new sentences both
    /// begin and end at, if its boundaries differ and its text is the same.
    private static func regroup(
        _ old: [SentenceEntry], from first: Int, _ new: [TTSSentence], _ sentenceAtOffset: [Int: Int]
    ) -> (lastOld: Int, spoken: [Int])? {
        guard let firstNew = sentenceAtOffset[old[first].utf16Range.lowerBound],
              new[firstNew].sentence.range != old[first].utf16Range else {
            // No sentence starts here, or the same boundaries: the hash alone decides.
            return nil
        }
        // A sentence is cut into, or merged from, a handful of others; anything bigger is
        // not worth the hashing.
        let maxGroup = 16
        var lastOld = first
        var lastNew = firstNew
        while old[lastOld].utf16Range.upperBound != new[lastNew].sentence.range.upperBound {
            if old[lastOld].utf16Range.upperBound < new[lastNew].sentence.range.upperBound {
                lastOld += 1
                guard lastOld < old.count, lastOld - first < maxGroup,
                      old[lastOld].utf16Range.lowerBound >= old[lastOld - 1].utf16Range.upperBound else { return nil }
            } else {
                lastNew += 1
                guard lastNew < new.count, lastNew - firstNew < maxGroup,
                      new[lastNew].sentence.range.lowerBound >= new[lastNew - 1].sentence.range.upperBound else { return nil }
            }
        }
        let spoken = (firstNew...lastNew).filter { !new[$0].isSkipped }
        guard !spoken.isEmpty,
              speaksTheSame(old[first...lastOld].map(\.hash), as: spoken.map { new[$0].ttsText }) else { return nil }
        return (lastOld, spoken)
    }

    /// True when `texts`, joined, is the text the hashes were made from, cut at other places.
    /// Whitespace at the cuts may differ, since each sentence's TTS text is trimmed.
    private static func speaksTheSame(_ hashes: [SentenceHash], as texts: [String]) -> Bool {
        ["", " "].contains { joiner in
            let joined = texts.joined(separator: joiner)
            let text = Array(joined)
            guard text.count <= 1500 else { return false }
            // The UTF-8 bytes of the text and where each character's bytes begin.
            let bytes = Array(joined.utf8)
            var starts = [0]
            starts.reserveCapacity(text.count + 1)
            for character in text { starts.append(starts[starts.count - 1] + character.utf8.count) }
            var position = 0
            for (index, hash) in hashes.enumerated() {
                while position < text.count, text[position].isWhitespace { position += 1 }
                guard position < text.count,
                      let end = end(of: hash, in: bytes, characterStarts: starts, from: position,
                                    isLast: index == hashes.count - 1) else { return false }
                position = end
            }
            return true
        }
    }

    /// Where the sentence of `hash` ends if it starts at character `start`: the last one
    /// runs to the end of the text, any other ends before it. SHA-256 is fed one character
    /// at a time, so each candidate end costs one finalization (`SentenceHash`: the first 16
    /// bytes of the digest of the UTF-8 bytes), not a hash of its own.
    private static func end(
        of hash: SentenceHash, in bytes: [UInt8], characterStarts starts: [Int], from start: Int, isLast: Bool
    ) -> Int? {
        let wanted = digestPrefix(of: hash)
        let count = starts.count - 1
        var hasher = SHA256()
        for end in start + 1...count {
            hasher.update(data: bytes[starts[end - 1]..<starts[end]])
            guard isLast ? end == count : end < count else { continue }
            if hasher.finalize().prefix(wanted.count).elementsEqual(wanted) { return end }
        }
        return nil
    }

    /// The digest bytes `hash.hex` spells (32 lowercase hex digits, so 16 bytes).
    private static func digestPrefix(of hash: SentenceHash) -> [UInt8] {
        let digits = Array(hash.hex.utf8)
        func value(_ digit: UInt8) -> UInt8 { digit <= UInt8(ascii: "9") ? digit - UInt8(ascii: "0") : digit - UInt8(ascii: "a") + 10 }
        return stride(from: 0, to: digits.count - 1, by: 2).map { value(digits[$0]) << 4 | value(digits[$0 + 1]) }
    }
}
