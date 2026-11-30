import CoreModel
import Foundation
import Testing
@testable import TTSPlanning

@Suite struct CapBelowTheAheadBuffer {
    /// Piece `number` covers characters number×700 ..< (number+1)×700: 50 s of audio made at
    /// 3x, about 0.9 MB.
    private func piece(_ number: Int, book: String = "A", played: TimeInterval? = nil) -> StoredPiece {
        StoredPiece(
            bookID: book, chapterIndex: 0, utf16Range: number * 700..<(number + 1) * 700,
            sentences: [], fingerprint: testVoice, duration: 50, byteCount: 903_000,
            createdAt: testDate.addingTimeInterval(1000 + Double(number)),
            lastPlayed: played.map { testDate.addingTimeInterval($0) }
        )
    }

    /// Speed is a synthesis setting (design-2 §1.7): stored audio is already at the speed,
    /// so 60 minutes ahead is 60 minutes of stored audio (72 pieces of 50 s, 65 MB) under a
    /// 50 MB cap, whatever the speed.
    private var policy: BufferPolicy {
        BufferPolicy(settings: BufferSettings(aheadMinutes: 60, behind: .keepAll, sizeCapBytes: 50_000_000))
    }

    private var pieces: [StoredPiece] {
        (0..<6).map { piece($0, played: Double($0)) } + (6..<78).map { piece($0) }
    }

    private let resume = ["A": TextPosition(chapterIndex: 0, utf16Offset: 6 * 700)]

    @Test func theAudioThePlayingBookStillWantsIsNotEvicted() {
        let pieces = pieces
        let plan = policy.evictionPlan(pieces: pieces, resumePositions: resume, playingBookID: "A")
        // Only heard audio goes; evicting anything ahead would just be bought again.
        #expect(plan.overCap == (0..<6).map { pieces[$0].id })
        #expect(plan.behind == [])

        // Audio beyond the wanted window is not protected, and goes farthest first.
        let longer = pieces + (78..<82).map { piece($0) }
        let beyond = policy.evictionPlan(pieces: longer, resumePositions: resume, playingBookID: "A")
        #expect(beyond.overCap == (0..<6).map { longer[$0].id } + [81, 80, 79, 78].map { longer[$0].id })
    }

    @Test func unheardAudioGoesFarthestFromThePlayheadFirst() {
        // No book is playing: the cap holds, but what is played next is the last to go.
        let pieces = pieces
        let plan = policy.evictionPlan(pieces: pieces, resumePositions: resume)
        let evicted = plan.overCap.map { id in pieces.firstIndex { $0.id == id }! }
        // 70.4 MB stored, 50 MB allowed: 23 pieces. Heard ones first, then from the far end.
        #expect(evicted == Array(0..<6) + Array((61..<78).reversed()))
    }

    @Test func anotherBooksWindowIsNotProtected() {
        let other = (0..<70).map { piece($0, book: "B") }
        let positions = ["A": TextPosition(chapterIndex: 0, utf16Offset: 0), "B": TextPosition(chapterIndex: 0, utf16Offset: 0)]
        let plan = policy.evictionPlan(pieces: other, resumePositions: positions, playingBookID: "A")
        // 63.2 MB of book B under 50 MB: 15 pieces go, from its far end.
        #expect(plan.overCap == (55..<70).reversed().map { other[$0].id })
    }
}

@Suite struct FirstPieceAfterTroubleSizes {
    /// PLAN 6.7 rule 3 (draft 6). Replaces `aProbeStartsAtTheFirstSentenceThatFits`: the old
    /// probe skipped a long sentence to stay small. The first text after trouble is audio that
    /// gets played, so it starts at the sentence playback needs next and never passes one over.
    @Test func theFirstPieceAfterTroubleStartsAtTheSentencePlaybackNeedsNext() throws {
        // 0: 140 characters, 1: 40, 2: 30, 3: 60
        let sentences = syntheticSentences([140, 40, 30, 60])
        let planner = PiecePlanner(sentences: sentences)

        // A single sentence longer than the cap is still sent whole.
        let first = try #require(planner.firstPieceAfterTrouble(in: 0..<4))
        #expect(first.sentenceRange == 0..<1)
        #expect(first.characterCount == 140)
        #expect(first.sizeLimit == 80)

        // From the next sentence: whole sentences up to 80 characters.
        let second = try #require(planner.firstPieceAfterTrouble(in: 1..<4))
        #expect(second.sentenceRange == 1..<3)
        #expect(second.characterCount == 70)
        #expect(planner.firstPieceAfterTrouble(in: 3..<4)?.characterCount == 60)
        // It is the first piece of the capped plan: nothing is planned differently later.
        #expect(first == planner.plan(hole: 0..<4, mode: .capped(maxCharacters: 80))[0])

        // No larger than what the last response delivered ...
        #expect(planner.firstPieceAfterTrouble(in: 1..<4, lastDeliveredCharacters: 50)?.sentenceRange == 1..<2)
        #expect(planner.firstPieceAfterTrouble(in: 1..<4, lastDeliveredCharacters: 50)?.sizeLimit == 50)
        #expect(planner.firstPieceAfterTrouble(in: 1..<4, lastDeliveredCharacters: 500)?.characterCount == 70)
        // ... and one sentence when nothing arrived.
        #expect(planner.firstPieceAfterTrouble(in: 1..<4, lastDeliveredCharacters: 0)?.sentenceRange == 1..<2)
        // The cap cannot be raised above 80, only lowered.
        #expect(planner.firstPieceAfterTrouble(in: 1..<4, maxCharacters: 300)?.characterCount == 70)
        #expect(planner.firstPieceAfterTrouble(in: 1..<4, maxCharacters: 40)?.characterCount == 40)
        // Nothing to say: no request.
        #expect(planner.firstPieceAfterTrouble(in: 4..<4) == nil)
        #expect(PiecePlanner(sentences: syntheticSentences([10, 10], skipped: [0, 1])).firstPieceAfterTrouble(in: 0..<2) == nil)
    }

    /// Replaces `aProbeNeverExceedsItsCapOnRandomText`.
    @Test func theFirstPieceAfterTroubleIsAtMostEightyCharactersOrOneSentence() {
        var rng = SplitMix64(seed: 77)
        for _ in 0..<50 {
            let sentences = ttsSentences(for: randomChapterText(paragraphs: 30, using: &rng))
            let planner = PiecePlanner(sentences: sentences, requestSize: 700)
            for start in stride(from: 0, to: sentences.count, by: 7) {
                let hole = start..<min(start + 20, sentences.count)
                let spoken = spokenIndices(sentences, in: hole)
                guard let piece = planner.firstPieceAfterTrouble(in: hole) else {
                    #expect(spoken.isEmpty)
                    continue
                }
                // Starts at the first sentence that needs audio; skipped ones in front ride along.
                #expect(piece.sentenceRange.lowerBound == hole.lowerBound)
                #expect(piece.sentences.first?.utf16Range == sentences[spoken[0]].sentence.range)
                #expect(piece.sentenceRange.upperBound <= hole.upperBound)
                #expect(piece.characterCount <= 80 || piece.sentences.count == 1)
                #expect(piece.characterCount > 0)
                // Ends at a sentence end: whole sentences only.
                #expect(piece.sentences == spokenIndices(sentences, in: piece.sentenceRange).map {
                    StoredPiece.SentenceEntry(utf16Range: sentences[$0].sentence.range, hash: sentences[$0].hash!)
                })
                // The last delivered size is honored the same way.
                let smaller = planner.firstPieceAfterTrouble(in: hole, lastDeliveredCharacters: 30)!
                #expect(smaller.characterCount <= 30 || smaller.sentences.count == 1)
                #expect(smaller.sentenceRange.lowerBound == hole.lowerBound)
            }
        }
    }
}
