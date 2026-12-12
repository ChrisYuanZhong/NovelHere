import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// The listening place and text replacements that take the text under it away (decision
/// 121, `HeldTextAnchor`): a rule that deletes the sentence at the playhead, or empties the
/// chapter, moves the playhead to what is left but never the place stored, and taking the
/// rule back brings the playhead back.
@MainActor @Suite struct HeldTextAnchorTests {
    private func textRule(_ pattern: String, _ replacement: String, isRegex: Bool = false) -> ReplacementRule {
        ReplacementRule(
            pattern: pattern, replacement: replacement, isRegex: isRegex, scope: .displayAndTTS, bookID: Fixture.bookID)
    }

    private func deleting(_ chapter: Int, _ index: Int) -> ReplacementRule {
        textRule(Fixture.sentence(chapter, index), "")
    }

    /// A rule that matches too much: everything of chapter `chapter`.
    private func emptying(_ chapter: Int) -> ReplacementRule {
        textRule("第\(chapter)章[\\s\\S]+", "", isRegex: true)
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

    private func place(_ chapter: Int, _ range: Range<Int>) -> TextPosition {
        TextPosition(chapterIndex: chapter, utf16Offset: range.lowerBound)
    }

    @Test func aRuleThatDeletesThePausedSentenceGivesThePlaceBackWhenItGoes() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        let old = await harness.chapter(0)
        let anchor = old.sentences[3].storedRange
        _ = try await harness.openAndPlay(at: .text(place(0, anchor)))
        await harness.play(item: 0)
        await harness.coordinator.pause()
        await harness.settle()
        await harness.coordinator.positionWriter.flushed()
        let saves = harness.positions.saves
        #expect(saves.last?.position == place(0, anchor))

        // The sentence goes: the playhead is on the one after it.
        await setRules([deleting(0, 3)], on: harness)
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.highlighted == harness.sentence(0, 3))
        #expect(harness.coordinator.snapshot.sentence?.storedRange == old.sentences[4].storedRange)
        // Another rule elsewhere, which leaves the sentences where they are, changes nothing.
        await setRules([deleting(0, 3), textRule("第0句，写一点文字", "第0句，写了许多文字")], on: harness)
        #expect(harness.highlighted == harness.sentence(0, 3))

        // The rule is taken back: the playhead is where it was, and nothing was written.
        await setRules([], on: harness)
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.highlighted == harness.sentence(0, 3))
        #expect(harness.coordinator.snapshot.sentence?.storedRange == anchor)
        #expect(harness.coordinator.heldTextAnchor == nil)
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.saves == saves)
    }

    /// While the playhead stands where the rule put it, what is written is the place it
    /// was at, not the place it was moved to.
    @Test func aPauseAfterTheSentencePlayingWasDeletedWritesThePlaceItWasAt() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        let old = await harness.chapter(0)
        let anchor = old.sentences[2].storedRange
        _ = try await harness.openAndPlay(at: .text(place(0, anchor)))
        await harness.play(item: 0)

        await setRules([deleting(0, 2)], on: harness)
        #expect(harness.coordinator.lifecycle.phase == .playing)
        #expect(harness.highlighted == harness.sentence(0, 2))
        #expect(harness.coordinator.snapshot.sentence?.storedRange == old.sentences[3].storedRange)
        await harness.coordinator.pause()
        await harness.settle()
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.saves.last?.position == place(0, anchor))
        // The progress through the book is counted from there too.
        let progress = try #require(await harness.coordinator.listeningProgress())
        #expect(abs(progress.bookFraction - Double(anchor.lowerBound) / Double(old.text.utf16.count)) < 1e-9)

        await setRules([], on: harness)
        #expect(harness.highlighted == harness.sentence(0, 2))
        #expect(harness.coordinator.snapshot.sentence?.storedRange == anchor)
    }

    /// Listening on from where the rule put the playhead makes that the place.
    @Test func listeningOnLetsThePlaceGo() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        let old = await harness.chapter(0)
        _ = try await harness.openAndPlay(at: .text(place(0, old.sentences[1].storedRange)))
        await harness.play(item: 0)
        await setRules([deleting(0, 1)], on: harness)
        #expect(harness.coordinator.textAnchor != nil)

        let new = await harness.chapter(0)
        let records = [Fixture.piece(new, sentences: 0..<5)]
        for record in records { harness.pieces.add(record) }
        await harness.publish(Fixture.audio(new, stored: records, revision: 2))
        await harness.play(item: 0)
        #expect(harness.highlighted == harness.sentence(0, 1))
        #expect(harness.coordinator.textAnchor != nil)
        // The next sentence is reached: written, as its own place.
        await harness.play(item: 0, atSeconds: harness.startSeconds(of: harness.queue[0]) + 2.5)
        await harness.advance(by: 2.5)
        #expect(harness.highlighted == harness.sentence(0, 2))
        #expect(harness.coordinator.heldTextAnchor == nil)
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.saves.last?.position == place(0, old.sentences[3].storedRange))
    }

    /// A rule that matches too much empties the last chapter while it plays: playback is
    /// paused where it was, instead of ending the book and clearing its listening position.
    @Test func emptyingTheLastChapterWhilePlayingPausesAndKeepsTheListeningPosition() async throws {
        let harness = twoChapters()
        await harness.store(chapter: 1, [0..<6])
        await harness.start()
        let old = await harness.chapter(1)
        let anchor = old.sentences[2].storedRange
        _ = try await harness.openAndPlay(at: .text(place(1, anchor)))
        await harness.play(item: 0)
        await harness.coordinator.positionWriter.flushed()
        let clears = harness.positions.clears.count

        await setRules([emptying(1)], on: harness, chapter: 1)
        #expect((await harness.chapter(1)).sentences.isEmpty)
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(!harness.coordinator.hasEnded)
        #expect(harness.coordinator.snapshot.hasListeningPosition)
        #expect(harness.coordinator.playhead.chapterIndex == 1)
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.clears.count == clears)
        #expect(harness.positions.saves.last?.position == place(1, anchor))
        #expect(harness.playbackEvents.contains(.endOfBook) == false)

        // The rule is taken back: paused on the sentence that was playing.
        await setRules([], on: harness, chapter: 1)
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.highlighted == harness.sentence(1, 2))
        #expect(harness.coordinator.snapshot.sentence?.storedRange == anchor)
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.queue.first?.sentences.first == harness.sentence(1, 2))
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.saves.last?.position == place(1, anchor))
    }

    /// The same in a chapter that is not the last: playback does not go on into the next
    /// chapter and write its start as the place.
    @Test func emptyingThePlayingChapterDoesNotMoveOnToTheNext() async throws {
        let harness = twoChapters()
        await harness.store(chapter: 0, [0..<6])
        await harness.store(chapter: 1, [0..<6])
        await harness.start()
        let old = await harness.chapter(0)
        let anchor = old.sentences[4].storedRange
        _ = try await harness.openAndPlay(at: .text(place(0, anchor)))
        await harness.play(item: 0)

        await setRules([emptying(0)], on: harness)
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.coordinator.playhead == harness.sentence(0, 0))
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.saves.allSatisfy { $0.position.chapterIndex == 0 })
        #expect(harness.positions.saves.last?.position == place(0, anchor))

        await setRules([], on: harness)
        #expect(harness.highlighted == harness.sentence(0, 4))
        #expect(harness.coordinator.snapshot.sentence?.storedRange == anchor)
    }

    /// A chapter that could not be read at the change is split otherwise when it can be:
    /// the next play starts the sentence that holds the place, not the sentence the old
    /// index names now.
    @Test func aChapterReadAgainAfterAFailedChangeStartsAtTheSamePlace() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        let old = await harness.chapter(0)
        let anchor = old.sentences[3].storedRange
        _ = try await harness.openAndPlay(at: .text(place(0, anchor)))
        await harness.play(item: 0)

        harness.bookText.breakChapter(0)
        harness.text.setRules([deleting(0, 1)], bookID: Fixture.bookID)
        await harness.waitUntil { harness.coordinator.snapshot.state == .paused }
        await harness.settle()
        #expect(harness.coordinator.snapshot.lastError == .bookUnavailable(.textUnavailable))
        #expect(harness.coordinator.unplacedTextAnchor?.position.position == place(0, anchor))
        // What the pause wrote is the place, and the scheduler is told the place too.
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.saves.last?.position == place(0, anchor))
        #expect(harness.scheduler.lastDemand?.playheadStoredOffset == anchor.lowerBound)

        harness.bookText.repairChapter(0)
        let new = await harness.chapter(0)
        let records = [Fixture.piece(new, sentences: 0..<5)]
        for record in records { harness.pieces.add(record) }
        harness.setAudio(Fixture.audio(new, stored: records, revision: 2))
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(0, 2))
        #expect(harness.coordinator.snapshot.sentence?.storedRange == anchor)
        #expect(harness.queue.first?.sentences.first == harness.sentence(0, 2))
        #expect(harness.coordinator.heldTextAnchor == nil)
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.saves.last?.position == place(0, anchor))
    }

    /// And a change of the text that follows the failed one (the library sends one when its
    /// rules load again) finds the place, not the chapter's start.
    @Test func aSecondChangeAfterAFailedOneFindsThePlace() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        let old = await harness.chapter(0)
        let anchor = old.sentences[3].storedRange
        _ = try await harness.openAndPlay(at: .text(place(0, anchor)))
        await harness.play(item: 0)

        harness.bookText.breakChapter(0)
        harness.text.setRules([deleting(0, 1)], bookID: Fixture.bookID)
        await harness.waitUntil { harness.coordinator.snapshot.state == .paused }
        await harness.settle()
        harness.bookText.repairChapter(0)
        await harness.coordinator.handleTextChange(.textChanged(bookID: nil))
        await harness.settle()
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.highlighted == harness.sentence(0, 2))
        #expect(harness.coordinator.snapshot.sentence?.storedRange == anchor)
    }

    /// A chapter only read ahead (assembly at its start, nothing queued from it) whose split
    /// changed: the scheduler's audio of the new split came while the coordinator still held
    /// the old chapter and was refused; after its own change it reads that audio, since the
    /// scheduler sends a chapter once.
    @Test func audioOfAChapterReadAheadIsReadAgainAfterItsSplitChanged() async throws {
        let harness = twoChapters()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        let oldNext = await harness.chapter(1)
        harness.setAudio(Fixture.audio(oldNext, listsVoice: true))
        let old = await harness.chapter(0)
        _ = try await harness.openAndPlay(at: .text(place(0, old.sentences[3].storedRange)))
        await harness.play(item: 0)
        // Chapter 0 is queued to its end, and chapter 1 has no audio yet.
        #expect(harness.coordinator.assembly.next == harness.sentence(1, 0))
        #expect(harness.queue.allSatisfy { $0.chapterIndex == 0 })
        let queued = harness.queue.map(\.id)

        // The scheduler heard of the change first: its audio of the new split reaches a
        // coordinator that still holds the old chapter, which refuses it; it is not sent again.
        let rules = [deleting(1, 1)]
        let next = PreparedChapter(
            bookID: Fixture.bookID, index: 1, stored: Fixture.chapter(1, paragraphs: [3, 3]), textHash: oldNext.textHash,
            rules: rules)
        try #require(next.sentences.count == 5)
        let records = [Fixture.piece(next, sentences: 0..<5)]
        for record in records { harness.pieces.add(record) }
        let audio = Fixture.audio(next, stored: records, revision: 2)
        harness.scheduler.setAudio(audio)
        await harness.coordinator.handleSchedulerEvent(.audio(audio))
        await harness.settle()
        #expect(harness.coordinator.book?.audio[1]?.sentences.count == 6)
        #expect(harness.queue.map(\.id) == queued)

        // Then the coordinator's own change.
        harness.text.setRules(rules, bookID: Fixture.bookID)
        await harness.waitUntil { harness.coordinator.book?.chapters[1]?.sentences.count == 5 }
        await harness.settle()

        #expect(harness.coordinator.book?.audio[1]?.sentences.count == 5)
        // Nothing playing was interrupted, and chapter 1 is queued behind it.
        #expect(Array(harness.queue.map(\.id).prefix(queued.count)) == queued)
        #expect(harness.queue.contains { $0.chapterIndex == 1 })
        #expect(harness.coordinator.snapshot.state == .playing)
    }

    /// The time left in the book counts the later chapters as changed by the text
    /// replacements in the measure the playing chapter is.
    @Test func theTimeLeftCountsLaterChaptersAsShown() async throws {
        let harness = twoChapters()
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .bookStart)
        await harness.settle()
        let stored = await harness.chapter(0)
        let later = Double((await harness.chapter(1)).text.utf16.count)
        let pace = harness.coordinator.audioSecondsPerCharacter()
        let plain = try #require(await harness.coordinator.listeningProgress())
        #expect(abs(plain.bookSecondsLeft - plain.chapterSecondsLeft - later * pace) < 1e-6)

        // A third of every chapter goes (two sentences of six).
        await setRules([textRule("第\\d章的第[14]句，写一点文字。", "", isRegex: true)], on: harness)
        let shown = await harness.chapter(0)
        #expect(shown.sentences.count == 4)
        let share = Double(shown.text.utf16.count) / Double(stored.text.utf16.count)
        #expect(share < 0.7)
        let progress = try #require(await harness.coordinator.listeningProgress())
        #expect(abs(progress.bookSecondsLeft - progress.chapterSecondsLeft - later * share * pace) < 1e-6)
    }

    /// The demand names the playhead's stored place beside its index, for a scheduler that
    /// holds the chapter split otherwise for a moment.
    @Test func theDemandCarriesThePlayheadsStoredPlace() async throws {
        let harness = Harness()
        let stored = await harness.chapter(0)
        harness.text.setRules([deleting(0, 0)], bookID: Fixture.bookID)
        await harness.store(chapter: 0, [0..<5])
        await harness.start()
        try await harness.coordinator.open(
            bookID: Fixture.bookID, at: .text(place(0, stored.sentences[3].sentence.range)))
        await harness.settle()
        #expect(harness.scheduler.lastDemand?.playhead == harness.sentence(0, 2))
        #expect(harness.scheduler.lastDemand?.playheadStoredOffset == stored.sentences[3].sentence.range.lowerBound)
    }
}
