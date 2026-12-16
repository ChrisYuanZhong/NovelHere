import CoreModel
import Foundation
import Testing
@testable import TTSPlanning

/// design-3 §7.1, §7.5, §7.6: derived holds, what deleting a download removes, and what a
/// Delete… of kept or other stored audio removes.
@Suite struct DownloadHoldTests {
    private let fast = VoiceFingerprint(
        serviceFamily: "azure", voice: "zh-CN-XiaoxiaoNeural", outputFormat: "audio-24khz-48kbitrate-mono-mp3",
        serverRate: "1.20")

    private func at(_ chapter: Int, _ offset: Int) -> TextPosition {
        TextPosition(chapterIndex: chapter, utf16Offset: offset)
    }

    /// One minute, 1 MB, over characters number×100 ..< (number+1)×100.
    private func piece(
        _ number: Int, book: String = "A", chapter: Int = 0, voice: VoiceFingerprint = testVoice, played: Bool = false
    ) -> StoredPiece {
        StoredPiece(
            bookID: book, chapterIndex: chapter, utf16Range: number * 100..<(number + 1) * 100, sentences: [],
            fingerprint: voice, duration: 60, byteCount: 1_000_000,
            createdAt: testDate.addingTimeInterval(Double(number)), lastPlayed: played ? testDate : nil)
    }

    private func hold(
        _ start: TextPosition, _ end: TextPosition, voices: Set<VoiceFingerprint>? = nil, book: String = "A"
    ) -> DownloadHold {
        DownloadHold(bookID: book, fingerprints: voices ?? [testVoice], start: start, end: end)
    }

    @Test func membershipByBookFingerprintAndOverlap() {
        let held = hold(at(1, 150), at(3, 50))
        // Overlapping the start, inside, in a chapter between, overlapping the end.
        #expect(held.holds(piece(1, chapter: 1)))
        #expect(held.holds(piece(5, chapter: 1)))
        #expect(held.holds(piece(40, chapter: 2)))
        #expect(held.holds(piece(0, chapter: 3)))
        // Touching an end is not overlapping.
        #expect(!held.holds(StoredPiece(
            bookID: "A", chapterIndex: 1, utf16Range: 50..<150, sentences: [], fingerprint: testVoice, duration: 1,
            byteCount: 1, createdAt: testDate)))
        #expect(!held.holds(StoredPiece(
            bookID: "A", chapterIndex: 3, utf16Range: 50..<80, sentences: [], fingerprint: testVoice, duration: 1,
            byteCount: 1, createdAt: testDate)))
        // Other chapters, another book, another voice, another speed of the same voice.
        #expect(!held.holds(piece(0, chapter: 0)))
        #expect(!held.holds(piece(9, chapter: 4)))
        #expect(!held.holds(piece(5, book: "B", chapter: 1)))
        #expect(!held.holds(piece(5, chapter: 1, voice: otherVoice)))
        #expect(!held.holds(piece(5, chapter: 1, voice: fast)))
        // A download's failover voices are held too.
        #expect(hold(at(1, 150), at(3, 50), voices: [testVoice, otherVoice]).holds(piece(5, chapter: 1, voice: otherVoice)))
        // An empty range holds nothing.
        #expect(!hold(at(1, 150), at(1, 150)).holds(piece(1, chapter: 1)))
        #expect(DownloadHold.heldIDs(of: [piece(1, chapter: 1), piece(0, chapter: 0)], by: [held]).count == 1)
        #expect(DownloadHold.heldIDs(of: [piece(1, chapter: 1)], by: []).isEmpty)
    }

    /// A download synthesizes only with its frozen settings: its hold names the frozen
    /// fingerprint, so a later edit of the config's live voice changes nothing it holds.
    /// Decision 121, PLAN 9 (a finished download stays finished after a change of the text
    /// rules): a hold and the pieces made for it are both in the stored text, so a text
    /// replacement, which moves only the shown text, takes no piece out of its hold; and a
    /// piece made under the rule for the same sentences lies in the hold as well.
    @Test func aHoldKeepsItsPiecesWhenATextRuleShiftsTheShownText() throws {
        var rng = SplitMix64(seed: 9)
        let text = "张三慢慢地走进了那间屋子。\n" + randomChapterText(paragraphs: 30, using: &rng)
        let before = ttsSentences(for: text)
        // A download of the middle of the chapter: from one sentence start to another.
        let range = before.count / 3..<2 * before.count / 3
        let held = DownloadHold(
            bookID: "book", fingerprints: [testVoice],
            start: at(0, before[range.lowerBound].sentence.range.lowerBound),
            end: at(0, before[range.upperBound - 1].sentence.range.upperBound))
        let pieces = PiecePlanner(sentences: before, requestSize: 200).plan(hole: range).map { stored($0) }
        #expect(pieces.count > 2)
        #expect(pieces.allSatisfy(held.holds))

        // The rule lengthens the text before the download by far more than a piece.
        let rule = ReplacementRule(
            pattern: "张三", replacement: String(repeating: "张三丰道长", count: 2_000), scope: .displayAndTTS)
        let (chapter, after) = shownSentences(for: text, rules: [rule])
        #expect(chapter.content.text.utf16.count > text.utf16.count + 900)
        // By shown offsets the same sentences now lie past the hold's end.
        let moved = try #require(after.firstIndex { $0.storedRange == before[range.lowerBound].sentence.range })
        #expect(after[moved].sentence.range.lowerBound > held.end.utf16Offset)
        // What is planned for them under the rule is in the hold all the same, and outside it
        // nothing is.
        let under = PiecePlanner(sentences: after, requestSize: 200)
        let again = under.plan(hole: moved..<moved + range.count).map { stored($0) }
        #expect(again.map(\.utf16Range) == pieces.map(\.utf16Range))
        #expect(again.allSatisfy(held.holds))
        #expect(!held.holds(stored(under.plan(hole: 0..<1)[0])))
        #expect(DownloadHold.heldIDs(of: pieces + again, by: [held]).count == pieces.count + again.count)
    }

    @Test func frozenFingerprintsKeepTheirPiecesAfterTheLiveVoiceChanged() {
        let frozen = testVoice
        let edited = VoiceFingerprint(
            serviceFamily: "azure", voice: "zh-CN-XiaoxiaoNeural", pitch: "+5%",
            outputFormat: "audio-24khz-48kbitrate-mono-mp3")
        let held = hold(at(0, 0), at(0, 1_000), voices: [frozen])
        #expect(held.holds(piece(3, voice: frozen)))
        #expect(!held.holds(piece(3, voice: edited)))
    }

    @Test func deletingADownloadKeepsWhatOthersNeed() {
        let pieces = (0..<10).map { piece($0) } + [piece(2, voice: otherVoice)]
        var pinned = pieces
        pinned[4].isPinned = true
        let download = hold(at(0, 0), at(0, 1_000))
        let other = hold(at(0, 700), at(0, 1_000))
        // The resume reserve (3 minutes from 200, per voice) and nothing playing.
        let reserved = BufferPolicy().reservedPieces(pinned, resumePositions: ["A": at(0, 200)])
        #expect(reserved == Set([2, 3, 4, 10].map { pinned[$0].id }))
        let removable = DownloadRelease.removable(download, others: [other], pieces: pinned, reserved: reserved)
        // Not: another download's (7...9), pinned (4), reserved (2...4), another voice.
        #expect(removable == [0, 1, 5, 6].map { pinned[$0].id })

        // The playing book's wanted ahead window is spared too.
        let playing = BufferPolicy(settings: BufferSettings(aheadMinutes: 5)).reservedPieces(
            pieces, resumePositions: ["A": at(0, 200)], playingBookID: "A")
        #expect(playing == Set([2, 3, 4, 5, 6, 10].map { pieces[$0].id }))
        #expect(DownloadRelease.removable(download, others: [], pieces: pieces, reserved: playing)
            == [0, 1, 7, 8, 9].map { pieces[$0].id })
        // Superseded voices get no reserve.
        let superseded = BufferPolicy().reservedPieces(pieces, resumePositions: ["A": at(0, 200)], currentFingerprints: [fast])
        #expect(superseded.isEmpty)
    }

    @Test func playedAudioCountsAsHistoryWithoutPinning() {
        var played = piece(1)
        played.lastPlayed = Date()
        let pieces = [piece(0), played, piece(2, played: true)]
        let totals = StorageRelease.totals(pieces: pieces, holds: [])
        #expect(totals[.behind]?.pieceCount == 2)
        #expect(totals[.ahead]?.pieceCount == 1)
        #expect(StorageRelease.removable(kind: .behind, pieces: pieces, holds: [], reserved: []).remove
            == [played.id, pieces[2].id])
        #expect(StorageRelease.removable(kind: .ahead, pieces: pieces, holds: [], reserved: []).remove
            == [pieces[0].id])
    }

    @Test func storedAudioKinds() {
        let held = hold(at(0, 0), at(0, 300))
        let pieces = [piece(0), piece(1, played: true), piece(5, played: true), piece(6), piece(7)]
        #expect(StoredAudioKind.of(pieces[1], isHeld: true) == .downloads)
        #expect(StoredAudioKind.of(pieces[2], isHeld: false) == .behind)
        #expect(StoredAudioKind.of(pieces[3], isHeld: false) == .ahead)
        let totals = StorageRelease.totals(pieces: pieces, holds: [held, held])
        // A piece two downloads share counts once.
        #expect(totals[.downloads] == StoredAudioTotal(pieceCount: 2, byteCount: 2_000_000, seconds: 120))
        #expect(totals[.behind] == StoredAudioTotal(pieceCount: 1, byteCount: 1_000_000, seconds: 60))
        #expect(totals[.ahead] == StoredAudioTotal(pieceCount: 2, byteCount: 2_000_000, seconds: 120))
        #expect(StorageRelease.totals(pieces: [], holds: [])[.behind] == .zero)
    }

    @Test func deletingEitherBufferRespectsHoldsAndReserves() {
        let pieces = (0..<10).map { piece($0, played: $0 >= 5) }
        let held = hold(at(0, 0), at(0, 200))
        let reserved = BufferPolicy().reservedPieces(pieces, resumePositions: ["A": at(0, 500)])
        #expect(reserved == Set([5, 6, 7].map { pieces[$0].id }))
        // Unplayed audio: 2...4 (0 and 1 are held).
        let other = StorageRelease.removable(kind: .ahead, pieces: pieces, holds: [held], reserved: reserved)
        #expect(other == StorageRelease(remove: [2, 3, 4].map { pieces[$0].id }))
        // History: 8 and 9 go; 5...7 are the resume reserve, stay.
        let kept = StorageRelease.removable(kind: .behind, pieces: pieces, holds: [held], reserved: reserved)
        #expect(kept.remove == [8, 9].map { pieces[$0].id })
        // Downloads are deleted one by one in their list.
        #expect(StorageRelease.removable(kind: .downloads, pieces: pieces, holds: [held], reserved: []) == StorageRelease())
        // A held played piece is a download's, never kept audio.
        let heldPinned = hold(at(0, 800), at(0, 1_000))
        #expect(StorageRelease.removable(kind: .behind, pieces: pieces, holds: [heldPinned], reserved: []).remove
            == [5, 6, 7].map { pieces[$0].id })
    }

    @Test func downloadWordsMatchTheSchema() {
        #expect(DownloadState.allCases.map(\.rawValue) == ["active", "paused", "finished"])
        #expect(DownloadPauseReason.allCases.map(\.rawValue) == ["user", "appClosed", "stoppedInBackground", "storage", "failed"])
        #expect(DownloadPauseReason.allCases.filter(\.continuesOnOpen) == [.appClosed, .stoppedInBackground])
        #expect(DownloadVoiceReason.allCases.map(\.rawValue) == ["start", "quota", "rejected", "busy", "manual"])
        #expect(StoredAudioKind.allCases.map(\.rawValue) == ["downloads", "ahead", "behind"])
        let id = DownloadID()
        #expect(UUID(uuidString: id.rawValue) != nil)
        #expect(DownloadID(rawValue: "a") < DownloadID(rawValue: "b"))
        #expect(id.description == id.rawValue)
    }
}
