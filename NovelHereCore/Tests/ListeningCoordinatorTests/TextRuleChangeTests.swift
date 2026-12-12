import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// Text replacements and the coordinator (decision 121): every position that crosses into
/// or out of it is in the stored text, its seek units count in the shown text it holds, and
/// a change of the book's text replacements never pauses playback: nothing is interrupted
/// when the chapters in use keep their sentences, and otherwise the sentence at the same
/// stored place starts over once.
@MainActor @Suite struct TextRuleChangeTests {
    /// A text rule ("显示 + 朗读") of the test book.
    private func textRule(_ pattern: String, _ replacement: String) -> ReplacementRule {
        ReplacementRule(pattern: pattern, replacement: replacement, scope: .displayAndTTS, bookID: Fixture.bookID)
    }

    /// Deletes sentence `index` of chapter `chapter` whole, so every later sentence of its
    /// chapter has an index one lower and a shown offset one sentence earlier.
    private func deleting(_ chapter: Int, _ index: Int) -> ReplacementRule {
        textRule(Fixture.sentence(chapter, index), "")
    }

    private func twoChapters() -> Harness {
        Harness(chapters: [Fixture.chapter(0, paragraphs: [3, 3]), Fixture.chapter(1, paragraphs: [3, 3])])
    }

    /// Sets the book's rules as the library would and waits until the coordinator holds
    /// chapter `chapter` prepared with them.
    private func setRules(_ rules: [ReplacementRule], on harness: Harness, chapter: Int = 0) async {
        harness.text.setRules(rules, bookID: Fixture.bookID)
        let expected = await harness.chapter(chapter)
        await harness.waitUntil { harness.coordinator.book?.chapters[chapter]?.text == expected.text }
        await harness.settle()
    }

    private func stops(_ harness: Harness) -> Int {
        harness.renderer.calls.filter { $0 == .stop }.count
    }

    @Test func aTextRuleElsewhereDoesNotInterruptPlayback() async throws {
        let harness = twoChapters()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay(at: .bookStart)
        await harness.play(item: 0)
        await harness.coordinator.positionWriter.flushed()
        let queued = harness.queue.map(\.id)
        let stopsBefore = stops(harness)
        let saves = harness.positions.saves.count

        // Another chapter loses a sentence: the chapters in use keep theirs.
        harness.text.setRules([deleting(1, 1)], bookID: Fixture.bookID)
        await harness.coordinator.handleTextChange(.textChanged(bookID: Fixture.bookID))
        await harness.settle()
        #expect(harness.queue.map(\.id) == queued)
        #expect(stops(harness) == stopsBefore)
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.highlighted == harness.sentence(0, 0))

        // The playing chapter's text changes inside its sentences, which stay where they are
        // in the stored text: still nothing is interrupted, and the snapshot shows the
        // sentence as the new text has it.
        let before = try #require(harness.coordinator.snapshot.sentence)
        await setRules([deleting(1, 1), textRule("写一点文字", "写了许多许多的文字")], on: harness)
        #expect(harness.queue.map(\.id) == queued)
        #expect(stops(harness) == stopsBefore)
        #expect(harness.coordinator.snapshot.state == .playing)
        let after = try #require(harness.coordinator.snapshot.sentence)
        #expect(after.sentenceIndex == 0)
        #expect(after.storedRange == before.storedRange)
        #expect(after.utf16Range.count == before.utf16Range.count + 4)
        #expect(harness.coordinator.snapshot.sentenceText?.contains("许多许多") == true)
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.saves.count == saves)
    }

    @Test func aTextRuleInThePlayingChapterRestartsTheSentenceAndPlaysOn() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        let old = await harness.chapter(0)
        let anchor = old.sentences[3].storedRange
        _ = try await harness.openAndPlay(at: .text(TextPosition(chapterIndex: 0, utf16Offset: anchor.lowerBound)))
        await harness.play(item: 0)
        #expect(harness.highlighted == harness.sentence(0, 3))
        await harness.coordinator.positionWriter.flushed()
        let saves = harness.positions.saves.count
        let stopsBefore = stops(harness)

        // Sentence 1 goes: the sentence playing is sentence 2 of the chapter now.
        await setRules([deleting(0, 1)], on: harness)
        let new = await harness.chapter(0)
        #expect(new.sentences.count == 5)
        #expect(harness.highlighted == harness.sentence(0, 2))
        #expect(harness.coordinator.snapshot.sentence?.storedRange == anchor)
        #expect(harness.coordinator.snapshot.sentence?.utf16Range == new.sentences[2].sentence.range)
        // What was queued counted in the old sentences: thrown away, once.
        #expect(stops(harness) == stopsBefore + 1)
        // Not paused: the scheduler's audio is still of the old split, which is never played
        // from, so playback waits for the audio of the new one.
        #expect(harness.coordinator.lifecycle.phase == .playing)
        #expect(harness.coordinator.snapshot.state != .paused)
        #expect(harness.queue.isEmpty)
        #expect(harness.session.deactivations == 0)

        // The scheduler read the text again: the sentence starts over and playback goes on.
        let records = [Fixture.piece(new, sentences: 0..<5)]
        for record in records { harness.pieces.add(record) }
        await harness.publish(Fixture.audio(new, stored: records, revision: 2))
        #expect(harness.queue.first?.sentences.first == harness.sentence(0, 2))
        await harness.play(item: 0)
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.highlighted == harness.sentence(0, 2))
        // The listener changed a rule, not the place: nothing was written for it.
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.saves.count == saves)
    }

    /// The scheduler may hear of the change first: its audio of the new split reaches a
    /// coordinator that still holds the old one, which does not play from it; after its own
    /// change it reads that audio and goes on at once.
    @Test func audioOfTheNewSplitIsUsedOnlyOnceTheCoordinatorHoldsIt() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        let old = await harness.chapter(0)
        _ = try await harness.openAndPlay(at: .text(TextPosition(chapterIndex: 0, utf16Offset: old.sentences[3].storedRange.lowerBound)))
        await harness.play(item: 0)
        let queued = harness.queue.map(\.id)

        harness.text.setRules([deleting(0, 1)], bookID: Fixture.bookID)
        let new = await harness.chapter(0)
        let records = [Fixture.piece(new, sentences: 0..<5)]
        for record in records { harness.pieces.add(record) }
        // The scheduler's event and the library's change reach the coordinator in either
        // order. While it still holds the old sentences it keeps the audio made over them,
        // and what it queued from it.
        harness.scheduler.setAudio(Fixture.audio(new, stored: records, revision: 2))
        await harness.coordinator.handleSchedulerEvent(.audio(Fixture.audio(new, stored: records, revision: 2)))
        if harness.coordinator.book?.chapters[0]?.sentences.count == 6 {
            #expect(harness.coordinator.book?.audio[0]?.sentences.count == 6)
            #expect(harness.queue.map(\.id) == queued)
        }

        await harness.waitUntil { harness.coordinator.book?.chapters[0]?.sentences.count == 5 }
        await harness.settle()
        #expect(harness.coordinator.book?.audio[0]?.sentences.count == 5)
        #expect(harness.highlighted == harness.sentence(0, 2))
        #expect(harness.queue.first?.sentences.first == harness.sentence(0, 2))
        #expect(harness.coordinator.lifecycle.phase == .playing)
    }

    @Test func pausedStaysPausedAtTheSameStoredPlace() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        let old = await harness.chapter(0)
        let anchor = old.sentences[4].storedRange
        _ = try await harness.openAndPlay(at: .text(TextPosition(chapterIndex: 0, utf16Offset: anchor.lowerBound)))
        await harness.play(item: 0)
        await harness.coordinator.pause()
        await harness.settle()
        await harness.coordinator.positionWriter.flushed()
        let saves = harness.positions.saves
        #expect(saves.last?.position.utf16Offset == anchor.lowerBound)

        await setRules([deleting(0, 0), deleting(0, 2)], on: harness)
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.highlighted == harness.sentence(0, 2))
        #expect(harness.coordinator.snapshot.sentence?.storedRange == anchor)
        #expect(harness.coordinator.snapshot.hasListeningPosition)
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.saves == saves)

        // The next play starts that sentence, and what it writes is the same stored place.
        let new = await harness.chapter(0)
        let records = [Fixture.piece(new, sentences: 0..<4)]
        for record in records { harness.pieces.add(record) }
        await harness.publish(Fixture.audio(new, stored: records, revision: 2))
        _ = try await harness.coordinator.play()
        await harness.settle()
        await harness.play(item: 0)
        #expect(harness.highlighted == harness.sentence(0, 2))
        await harness.coordinator.pause()
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.saves.last?.position == TextPosition(chapterIndex: 0, utf16Offset: anchor.lowerBound))
        #expect(harness.positions.saves.last?.chapterTextHash == old.textHash)
    }

    /// A place inside text a rule deletes is the sentence after the deletion.
    @Test func aPlayheadInDeletedTextMovesToTheSentenceAfterIt() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        let old = await harness.chapter(0)
        _ = try await harness.openAndPlay(at: .text(TextPosition(chapterIndex: 0, utf16Offset: old.sentences[1].storedRange.lowerBound)))
        await harness.play(item: 0)
        await setRules([deleting(0, 1)], on: harness)
        #expect(harness.highlighted == harness.sentence(0, 1))
        #expect(harness.coordinator.snapshot.sentence?.storedRange == old.sentences[2].storedRange)
        #expect(harness.coordinator.lifecycle.phase == .playing)
    }

    /// A chapter that cannot be prepared again leaves nothing of the old text to play on.
    @Test func aChapterThatCannotBeReadAgainPausesWithTheReason() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay(at: .bookStart)
        await harness.play(item: 0)
        harness.bookText.breakChapter(0)
        harness.text.setRules([deleting(0, 1)], bookID: Fixture.bookID)
        await harness.waitUntil { harness.coordinator.snapshot.state == .paused }
        await harness.settle()
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.coordinator.snapshot.lastError == .bookUnavailable(.textUnavailable))
        #expect(harness.queue.isEmpty)
    }

    @Test func theListeningPositionIsWrittenInStoredCoordinates() async throws {
        let harness = Harness()
        let stored = await harness.chapter(0)
        harness.text.setRules([deleting(0, 0)], bookID: Fixture.bookID)
        let shown = await harness.chapter(0)
        await harness.store(chapter: 0, [0..<5])
        await harness.start()
        // Shown sentence 2 is stored sentence 3: its stored start is a sentence further on.
        #expect(shown.sentences[2].storedRange == stored.sentences[3].sentence.range)
        #expect(shown.sentences[2].sentence.range.lowerBound < shown.sentences[2].storedRange.lowerBound)

        _ = try await harness.openAndPlay(at: .text(TextPosition(chapterIndex: 0, utf16Offset: stored.sentences[3].sentence.range.lowerBound + 2)))
        await harness.play(item: 0)
        #expect(harness.highlighted == harness.sentence(0, 2))
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.saves.last == StoredListeningPosition(
            position: TextPosition(chapterIndex: 0, utf16Offset: stored.sentences[3].sentence.range.lowerBound),
            chapterTextHash: stored.textHash))
        // The highlight is where the reader shows the sentence; its stored range beside it.
        #expect(harness.coordinator.snapshot.sentence?.utf16Range == shown.sentences[2].sentence.range)
        #expect(harness.coordinator.snapshot.sentence?.storedRange == stored.sentences[3].sentence.range)

        // A tap ("从这里朗读") hands a stored place too.
        try await harness.coordinator.seek(to: TextPosition(chapterIndex: 0, utf16Offset: stored.sentences[5].sentence.range.lowerBound + 1))
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(0, 4))
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.saves.last?.position.utf16Offset == stored.sentences[5].sentence.range.lowerBound)

        // A relaunch resumes the stored row at the same sentence.
        await harness.coordinator.pause()
        await harness.relaunch()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(0, 4))

        // The progress through the book is the stored offset over the stored lengths.
        let progress = try #require(await harness.coordinator.listeningProgress())
        let expected = Double(stored.sentences[5].sentence.range.lowerBound) / Double(stored.text.utf16.count)
        #expect(abs(progress.bookFraction - expected) < 1e-9)
    }

    @Test func stopWritesTheReaderPlaceInStoredCoordinates() async throws {
        let harness = Harness()
        let stored = await harness.chapter(0)
        harness.text.setRules([deleting(0, 0)], bookID: Fixture.bookID)
        await harness.store(chapter: 0, [0..<5])
        await harness.start()
        _ = try await harness.openAndPlay(at: .bookStart)
        await harness.play(item: 0)

        // The reader's place as it hands it over: in the stored text, inside stored sentence 4.
        let place = TextPosition(chapterIndex: 0, utf16Offset: stored.sentences[4].sentence.range.lowerBound + 3)
        await harness.coordinator.stopListening(bookID: Fixture.bookID, readerPlace: place, from: .reader)
        await harness.settle()
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.clears.last?.reading?.position == place)
        #expect(harness.coordinator.readingPlace(of: Fixture.bookID) == place)
        // The book sits at the sentence that holds it: shown sentence 3.
        #expect(harness.highlighted == harness.sentence(0, 3))
        #expect(!harness.coordinator.snapshot.hasListeningPosition)

        // The reader moves on; a play starts at the sentence that holds its stored place.
        harness.coordinator.setReadingPlace(
            TextPosition(chapterIndex: 0, utf16Offset: stored.sentences[2].sentence.range.lowerBound), bookID: Fixture.bookID)
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(0, 1))

        // With no reader on the book, Stop writes where listening stopped: stored as well.
        await harness.play(item: 0)
        await harness.coordinator.positionWriter.flushed()
        await harness.coordinator.stopListening(bookID: Fixture.bookID, readerPlace: nil, from: .miniPlayer)
        await harness.settle()
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.clears.last?.reading?.position
            == TextPosition(chapterIndex: 0, utf16Offset: stored.sentences[2].sentence.range.lowerBound))
    }

    /// The steps of a seek count in the shown text: each one starts at the shown start of
    /// the sentence the last one landed on, not at its stored offset, which here lies a
    /// sentence further on.
    @Test func seekStepsCountFromShownOffsets() async throws {
        let harness = Harness()
        harness.text.setRules([deleting(0, 0)], bookID: Fixture.bookID)
        await harness.store(chapter: 0, [0..<5])
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .bookStart)
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(0, 0))

        try await harness.coordinator.seek(SeekRequest(amount: 2, unit: .sentence, direction: .forward))
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(0, 2))
        try await harness.coordinator.seek(SeekRequest(amount: 1, unit: .sentence, direction: .forward))
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(0, 3))
        try await harness.coordinator.seek(SeekRequest(amount: 3, unit: .sentence, direction: .backward))
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(0, 0))
        // Characters count in the shown text as well: past shown sentence 0, into sentence 1.
        let shown = await harness.chapter(0)
        try await harness.coordinator.seek(
            SeekRequest(amount: shown.sentences[0].sentence.range.count + 2, unit: .character, direction: .forward))
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(0, 1))
    }
}
