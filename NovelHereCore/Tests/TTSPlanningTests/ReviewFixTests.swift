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
