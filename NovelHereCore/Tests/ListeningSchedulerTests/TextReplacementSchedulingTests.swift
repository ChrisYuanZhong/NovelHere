import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Synchronization
import Testing
import TTSControl
import TTSPlanning
@testable import AudioStore
@testable import ListeningScheduler

// Text replacements and the scheduler (decision 121): a change of them may split a chapter
// into other sentences, so a request in flight counts in sentences that are no longer the
// chapter's; and everything a download persists is in the stored text.

private let chapterZero = ChapterKey(bookID: TestBook.id, chapterIndex: 0)

@Suite struct TextReplacementFlightTests {
    /// A text rule ("显示 + 朗读") of the test book.
    static func textRule(_ pattern: String, _ replacement: String) -> ReplacementRule {
        ReplacementRule(pattern: pattern, replacement: replacement, scope: .displayAndTTS, bookID: TestBook.id)
    }

    /// The shown text of sentence `index` of chapter `chapter`.
    static func text(ofSentence index: Int, chapter: Int = 0, in harness: SchedulerHarness) async throws -> String {
        let prepared = try await harness.text.chapter(bookID: TestBook.id, index: chapter)
        let range = prepared.sentences[index].sentence.range
        let utf16 = Array(prepared.text.utf16)
        return String(decoding: utf16[range], as: UTF16.self)
    }

    /// A harness with its first request (sentences 0 and 1 of chapter 0) arriving.
    static func arriving() async throws -> (SchedulerHarness, [SynthesisEvent]) {
        let harness = try SchedulerHarness()
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, rate: 1.5)
        await harness.advance(by: 0.6)
        try #require(harness.requests.count == 1)
        try #require(await harness.piece(of: 0)?.range == 0..<2)
        let events = Responses.whole(Fixture.audio, chunks: 4)
        await harness.answer(0, with: Array(events.prefix(3)))
        try #require(await harness.scheduler.chapterAudio(for: chapterZero)?.arriving.count == 1)
        return (harness, events)
    }

    @Test func aFlightFromBeforeATextChangeIsNotAnnouncedAsArriving() async throws {
        let (harness, events) = try await Self.arriving()
        defer { harness.removeFiles() }
        let old = try await harness.sentences()

        // Sentence 0 goes: the piece's sentences 0..<2 are other sentences now.
        harness.text.setRules([Self.textRule(try await Self.text(ofSentence: 0, in: harness), "")], bookID: TestBook.id)
        await harness.settle()
        let new = try await harness.sentences()
        #expect(new.count == old.count - 1)
        #expect(new[0].storedRange == old[1].storedRange)
        #expect(new[0].hash == old[1].hash)
        let flight = try #require(await harness.scheduler.flights.values.first)
        #expect(flight.plannedBeforeTextChange)
        #expect(!flight.matches(new))
        // What it brings, in the chapter as it is now: the one sentence left inside its range.
        #expect(flight.sentencesInFlight(in: new) == RangeSet(0..<1))

        let audio = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        #expect(audio.sentences.count == new.count)
        #expect(audio.arriving.isEmpty)
        if case .arriving = audio.source(forSentence: 0) { Issue.record("the old split's piece is announced") }
        if case .arriving = audio.source(forSentence: 1) { Issue.record("the old split's piece is announced") }

        // Its audio is stored all the same, and serves the sentence that kept its text.
        await harness.answer(0, with: Array(events.dropFirst(3)))
        #expect(await harness.scheduler.flights.isEmpty)
        let stored = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        #expect(stored.arriving.isEmpty)
        #expect(stored.voices.first?.coverage.isCovered(0) == true)
        #expect(stored.voices.first?.coverage.isCovered(1) == false)
    }

    @Test func textAFlightFromBeforeATextChangeIsBringingIsNotBoughtTwice() async throws {
        let (harness, events) = try await Self.arriving()
        defer { harness.removeFiles() }
        let old = try await harness.sentences()
        let kept = old[1].ttsText

        harness.text.setRules([Self.textRule(try await Self.text(ofSentence: 0, in: harness), "")], bookID: TestBook.id)
        await harness.settle()
        // The playhead as the coordinator says it after its own change: the sentence that
        // was sentence 1. Its audio is on its way under the old indices; planning goes on
        // behind it.
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, generation: 2, rate: 1.5)
        await harness.advance(by: 6)
        #expect(harness.requests.dropFirst().allSatisfy { !$0.request.text.contains(kept) })

        await harness.answer(0, with: Array(events.dropFirst(3)))
        await harness.advance(by: 6)
        #expect(harness.requests.dropFirst().allSatisfy { !$0.request.text.contains(kept) })
        #expect(await harness.scheduler.chapterAudio(for: chapterZero)?.voices.first?.coverage.isCovered(0) == true)
    }

    /// A text rule that leaves the flight's sentences as they were (it changes another
    /// chapter) takes nothing from playback: the response is still played while it arrives.
    @Test func aFlightWhoseSentencesATextChangeKeepsIsStillAnnounced() async throws {
        let (harness, events) = try await Self.arriving()
        defer { harness.removeFiles() }
        harness.text.setRules(
            [Self.textRule(try await Self.text(ofSentence: 0, chapter: 1, in: harness), "")], bookID: TestBook.id)
        await harness.settle()
        let flight = try #require(await harness.scheduler.flights.values.first)
        #expect(flight.plannedBeforeTextChange)
        #expect(flight.matches(try await harness.sentences()))
        let audio = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        #expect(audio.arriving.count == 1)
        guard case .arriving = audio.source(forSentence: 1) else {
            Issue.record("the arriving response is no longer playable")
            return
        }
        await harness.answer(0, with: Array(events.dropFirst(3)))
        let stored = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        #expect(stored.voices.first?.coverage.isCovered(0) == true)
        #expect(stored.voices.first?.coverage.isCovered(1) == true)
    }

    /// A text rule that rewords a sentence of the response and leaves every sentence where
    /// it is: the response stays announced (playback may be playing it, and a piece being
    /// stored is never left out), and the reworded sentence, which it will never bring, is
    /// a hole at once and not when the old request has ended.
    @Test func aFlightWithARewordedSentenceIsStillAnnouncedAndTheNewTextIsNotHeldBack() async throws {
        let (harness, events) = try await Self.arriving()
        defer { harness.removeFiles() }
        let old = try await harness.sentences()
        // Two characters from inside sentence 1, replaced by two others.
        let inside = String(Array(try await Self.text(ofSentence: 1, in: harness))[2..<4])
        harness.text.setRules([Self.textRule(inside, "甲乙")], bookID: TestBook.id)
        await harness.settle()
        let new = try await harness.sentences()
        try #require(new.map(\.storedRange) == old.map(\.storedRange))
        try #require(new[1].hash != old[1].hash)
        try #require(new[0].hash == old[0].hash)

        let flight = try #require(await harness.scheduler.flights.values.first)
        #expect(flight.plannedBeforeTextChange)
        #expect(!flight.matches(new))
        #expect(flight.namesSameSentences(new))
        // It brings sentence 0 only: sentence 1 says something else now.
        #expect(flight.sentencesInFlight(in: new) == RangeSet(0..<1))
        let audio = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        #expect(audio.arriving.map(\.pieceID) == [flight.sink?.pieceID])
        guard case .arriving = audio.source(forSentence: 0) else {
            Issue.record("the arriving response is no longer playable")
            return
        }

        // Its audio is stored, and serves the sentence that kept its text; the other is a hole.
        await harness.answer(0, with: Array(events.dropFirst(3)))
        let stored = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        #expect(stored.arriving.isEmpty)
        #expect(stored.voices.first?.coverage.isCovered(0) == true)
        #expect(stored.voices.first?.coverage.isCovered(1) == false)
    }

    /// A pronunciation rule changes no sentence's place: flights are not checked for it.
    @Test func aPronunciationChangeMarksNoFlight() async throws {
        let (harness, _) = try await Self.arriving()
        defer { harness.removeFiles() }
        harness.text.setRules([ReplacementRule(pattern: "深冬", replacement: "冬天", scope: .ttsOnly)], bookID: TestBook.id)
        await harness.settle()
        #expect(await harness.scheduler.flights.values.first?.plannedBeforeTextChange == false)
        #expect(await harness.scheduler.chapterAudio(for: chapterZero)?.arriving.count == 1)
    }
}

@Suite struct TextReplacementDownloadTests {
    /// A download of a book with a text replacement: its range is found by the sentences'
    /// stored ranges, its pieces record stored ranges, and the cursor it reports is a
    /// position in the stored text.
    @Test func theCursorIsStoredCoordinates() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        let plain = try await harness.sentences()
        // Sentence 1 goes (its text is in the chapter once): every later sentence is shown a
        // sentence's length earlier than it is stored.
        harness.text.setRules(
            [TextReplacementFlightTests.textRule(try await TextReplacementFlightTests.text(ofSentence: 1, in: harness), "")],
            bookID: TestBook.id)
        let sentences = try await harness.sentences()
        #expect(sentences.count == plain.count - 1)
        #expect(sentences[20].storedRange == plain[21].sentence.range)
        #expect(sentences[20].sentence.range.lowerBound < sentences[20].storedRange.lowerBound)

        let recorder = DownloadEventRecorder()
        await harness.start()
        await recorder.start(harness.scheduler)
        // From stored sentence 5 to the end of stored sentence 30: shown sentences 4...29.
        let start = TextPosition(chapterIndex: 0, utf16Offset: plain[5].sentence.range.lowerBound)
        let end = TextPosition(chapterIndex: 0, utf16Offset: plain[30].sentence.range.upperBound)
        #expect(DownloadChapters.sentenceRange(sentences, chapter: 0, from: start, to: end) == 4..<30)
        let demand = harness.downloadDemand(start: start, end: end)
        await harness.setDownload(demand)
        var first = 0
        await harness.answerDownloads(from: &first, until: harness.clock.now() + 900)
        await harness.settle()

        #expect(recorder.coveredCount == 1)
        #expect(harness.noSentenceBoughtTwice())
        let bought = harness.piecesByRequest.values.reduce(into: Set<Int>()) { $0.formUnion($1.range) }
        #expect(bought == Set(4..<30))
        // Every cursor is the stored start of a sentence in the range, or the end.
        let starts = Set(sentences[4..<30].map(\.storedRange.lowerBound))
        let cursors = recorder.stored.compactMap(\.cursor)
        #expect(!cursors.isEmpty)
        #expect(cursors.allSatisfy { $0 == end || ($0.chapterIndex == 0 && starts.contains($0.utf16Offset)) })
        #expect(cursors.last == end)
        #expect(cursors == cursors.sorted())
        // The pieces lie inside the download's stored range, so its hold holds them all.
        let pieces = try await harness.store.storedPieces(bookID: TestBook.id, fingerprints: [demand.voice.fingerprint])
        #expect(!pieces.isEmpty)
        #expect(pieces.allSatisfy { $0.utf16Range.lowerBound >= start.utf16Offset && $0.utf16Range.upperBound <= end.utf16Offset })
        let hold = DownloadHold(bookID: TestBook.id, fingerprints: [demand.voice.fingerprint], start: start, end: end)
        #expect(pieces.allSatisfy { hold.holds($0.retentionPiece) })

        // The rule goes again: the shown text moves, the stored pieces do not, and the
        // download holds every one of them as before, and they serve every sentence of its
        // range under the new split: nothing is bought for it again.
        let requests = harness.requests.count
        harness.text.setRules([], bookID: TestBook.id)
        await harness.settle()
        let after = try await harness.store.storedPieces(bookID: TestBook.id, fingerprints: [demand.voice.fingerprint])
        #expect(after.map(\.id) == pieces.map(\.id))
        #expect(after.allSatisfy { hold.holds($0.retentionPiece) })
        let coverage = try #require(try await harness.store.storedAudio(
            bookID: TestBook.id, chapterIndex: 0, fingerprints: [demand.voice.fingerprint], sentences: plain
        )[demand.voice.fingerprint]?.coverage)
        #expect((5...30).allSatisfy { plain[$0].isSkipped || coverage.isCovered($0) })
        #expect(harness.requests.count == requests)
    }
}

@Suite struct TextReplacementPlanningTests {
    private static func playing(at sentence: Int, storedOffset: Int?) -> ListeningDemand {
        ListeningDemand(
            bookID: TestBook.id, playhead: SentencePosition(chapterIndex: 0, sentenceIndex: sentence), activity: .playing,
            rate: 1.5, seekGeneration: 1, playheadStoredOffset: storedOffset)
    }

    /// The scheduler hears of a change of the text before the coordinator says where the
    /// playhead is in the new sentences: it plans from the sentence that holds the playhead's
    /// stored place, not from the old index, which names another sentence now.
    @Test func thePlayheadFollowsItsStoredPlaceWhenTheSplitChanges() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        let old = try await harness.sentences()
        await harness.scheduler.update(Self.playing(at: 5, storedOffset: old[5].storedRange.lowerBound))
        await harness.settle()
        #expect(await harness.scheduler.demand.playhead.sentenceIndex == 5)

        // Sentence 0 goes: the sentence playing is sentence 4 of the chapter now.
        harness.text.setRules(
            [TextReplacementFlightTests.textRule(try await TextReplacementFlightTests.text(ofSentence: 0, in: harness), "")],
            bookID: TestBook.id)
        await harness.settle()
        let new = try await harness.sentences()
        try #require(new[4].storedRange == old[5].storedRange)
        #expect(await harness.scheduler.demand.playhead.sentenceIndex == 4)

        // A coordinator that has not heard of the change yet still counts in the old
        // sentences: its next demand is read by its stored place too.
        await harness.scheduler.update(Self.playing(at: 6, storedOffset: old[6].storedRange.lowerBound))
        await harness.settle()
        #expect(await harness.scheduler.demand.playhead.sentenceIndex == 5)
        // Once both hold the new sentences the index and the place agree, and the index stays.
        await harness.scheduler.update(Self.playing(at: 5, storedOffset: new[5].storedRange.lowerBound))
        await harness.settle()
        #expect(await harness.scheduler.demand.playhead.sentenceIndex == 5)
        // A demand with no stored place is taken by its index, as before.
        await harness.scheduler.update(Self.playing(at: 7, storedOffset: nil))
        await harness.settle()
        #expect(await harness.scheduler.demand.playhead.sentenceIndex == 7)
    }

    /// A chapter read that a change of the text passes is not kept: the pass that waited
    /// for it reads the chapter again and plans in the new sentences, which are the ones
    /// playback holds.
    @Test func aChapterReadAcrossATextChangeIsNotKept() async throws {
        let held = Mutex<HeldBookText?>(nil)
        let harness = try SchedulerHarness(bookText: { text in
            let wrapped = HeldBookText(text, readsBeforeHolding: true)
            held.withLock { $0 = wrapped }
            return wrapped
        })
        defer { harness.removeFiles() }
        let text = try #require(held.withLock { $0 })
        await harness.start()
        let old = try await harness.sentences()

        text.hold()
        let first = Task { await harness.scheduler.update(Self.playing(at: 0, storedOffset: nil)) }
        // The pass waits with the chapter as it was read.
        await text.waitForHeldRead()

        // The text changes, and the scheduler hears of it, while the read is on its way back.
        let before = await harness.scheduler.textGeneration
        harness.text.setRules(
            [TextReplacementFlightTests.textRule(try await TextReplacementFlightTests.text(ofSentence: 0, in: harness), "")],
            bookID: TestBook.id)
        for _ in 0..<1_000_000 {
            if await harness.scheduler.textGeneration != before { break }
            await Task.yield()
        }
        try #require(await harness.scheduler.textGeneration != before)
        text.release()
        await first.value
        await harness.settle()

        let new = try await harness.sentences()
        try #require(new.count == old.count - 1)
        let key = ChapterPlans.TextKey(chapter: chapterZero, speaksTitle: true)
        #expect(await harness.scheduler.plans.sentences[key]?.map(\.storedRange) == new.map(\.storedRange))
        #expect(await harness.scheduler.chapterAudio(for: chapterZero)?.sentences.count == new.count)
        // What was asked for is text of the chapter as it is now.
        let gone = old[0].ttsText
        #expect(harness.requests.allSatisfy { !$0.request.text.contains(gone) })
    }
}
