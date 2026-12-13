import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// Opening (PLAN 7: never autoplays), and play: session, renderer, check, queue (PLAN 7, 8).
@MainActor @Suite struct OpenAndPlayTests {
    @Test func startConfiguresTheRemoteCommandsAndPreparesTheRenderer() async {
        let harness = Harness()
        await harness.start()
        // Every command on, previous / next track among them (decision 59).
        #expect(harness.remote.all == [RemoteCommandConfiguration()])
        // The lock screen offers the whole range the app plays, as the app's speed menu does.
        let rates = RemoteCommandConfiguration().supportedRates
        #expect(rates.first == PlaybackRate.range.lowerBound)
        #expect(rates.last == PlaybackRate.range.upperBound)
        #expect(rates == rates.sorted())
        #expect(harness.renderer.calls.contains(.prepare))
        #expect(harness.coordinator.snapshot.state == .idle)
        #expect(harness.coordinator.snapshot.book == nil)
    }

    /// The active listening progress reopened (a launch, decision 91): paused at its stored
    /// sentence, on the lock screen. A book only opened to read is not (`ActiveProgressTests`).
    @Test func openingLeavesPlaybackPausedAtTheStoredSentence() async throws {
        let harness = Harness()
        let chapter = await harness.chapter(0)
        harness.positions.set(
            StoredListeningPosition(
                position: TextPosition(chapterIndex: 0, utf16Offset: chapter.sentences[4].sentence.range.lowerBound + 3),
                chapterTextHash: chapter.textHash),
            bookID: Fixture.bookID)
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        await harness.coordinator.restoreActiveProgress(bookID: Fixture.bookID)
        try await harness.coordinator.open(bookID: Fixture.bookID)
        await harness.settle()

        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.highlighted == harness.sentence(0, 4))
        #expect(harness.coordinator.snapshot.book?.title == "测试之书")
        #expect(harness.session.activations == 0)
        #expect(!harness.renderer.calls.contains(.play))
        #expect(harness.renderer.items.isEmpty)
        #expect(harness.nowPlaying.infos.last?.state == .paused)
        #expect(harness.nowPlaying.infos.last?.rate == 0)
        #expect(harness.scheduler.lastDemand?.activity == .paused)
        #expect(harness.scheduler.lastDemand?.seekGeneration == 1)
        #expect(harness.scheduler.lastDemand?.playhead == harness.sentence(0, 4))
        #expect(harness.scheduler.triggers == [.playbackCommand(startsPlayback: false)])
    }

    @Test func aChapterWhoseTextChangedStartsAtItsBeginning() async throws {
        let harness = Harness()
        let chapter = await harness.chapter(0)
        harness.positions.set(
            StoredListeningPosition(
                position: TextPosition(chapterIndex: 0, utf16Offset: chapter.sentences[4].sentence.range.lowerBound),
                chapterTextHash: "an older text"),
            bookID: Fixture.bookID)
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID)
        #expect(harness.highlighted == harness.sentence(0, 0))
    }

    /// A re-import put a chapter in front: the position names the old index and the hash
    /// of its chapter's text, which is now one chapter further on.
    @Test func aPositionWhoseChapterMovedResumesWhereItsTextIs() async throws {
        let harness = Harness(chapters: [
            Fixture.chapter(0, paragraphs: [2]), Fixture.chapter(1, paragraphs: [3]), Fixture.chapter(2, paragraphs: [3]),
        ])
        let moved = await harness.chapter(2)
        harness.positions.set(
            StoredListeningPosition(
                position: TextPosition(chapterIndex: 1, utf16Offset: moved.sentences[2].sentence.range.lowerBound),
                chapterTextHash: moved.textHash),
            bookID: Fixture.bookID)
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        #expect(harness.highlighted == harness.sentence(2, 2))
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .chapterStart)
        #expect(harness.highlighted == harness.sentence(2, 0))

        // An index past the end whose text no chapter has: the start of the book.
        let other = Harness(chapters: [Fixture.chapter(0, paragraphs: [2]), Fixture.chapter(1, paragraphs: [3])])
        other.positions.set(
            StoredListeningPosition(position: TextPosition(chapterIndex: 7, utf16Offset: 3), chapterTextHash: "gone"),
            bookID: Fixture.bookID)
        await other.start()
        try await other.coordinator.open(bookID: Fixture.bookID, at: .resume)
        #expect(other.highlighted == other.sentence(0, 0))
    }

    @Test func theStartOfTheBookPassesOverFrontMatter() async throws {
        let harness = Harness(chapters: [
            Fixture.chapter(0, paragraphs: [2], frontMatter: true), Fixture.chapter(1, paragraphs: [2]),
            Fixture.chapter(2, paragraphs: [2]),
        ], preferences: ListeningPreferences(skipsFrontMatter: true))
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .bookStart)
        #expect(harness.highlighted == harness.sentence(1, 0))
        // No stored position: resume is the start of the book too.
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        #expect(harness.highlighted == harness.sentence(1, 0))
    }

    @Test func aChapterOrAPlaceInTheTextCanBeOpened() async throws {
        let harness = Harness(chapters: [Fixture.chapter(0, paragraphs: [2]), Fixture.chapter(1, paragraphs: [3])])
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .chapter(1))
        #expect(harness.highlighted == harness.sentence(1, 0))
        let chapter = await harness.chapter(1)
        let inside = TextPosition(chapterIndex: 1, utf16Offset: chapter.sentences[2].sentence.range.lowerBound + 4)
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .text(inside))
        #expect(harness.highlighted == harness.sentence(1, 2))
        #expect(harness.scheduler.lastDemand?.seekGeneration == 2)
        await #expect(throws: PlaybackError.bookUnavailable(.chapterOutOfRange(7))) {
            try await harness.coordinator.open(bookID: Fixture.bookID, at: .chapter(7))
        }
    }

    /// Opening another book writes the open one's position only when it moved: a book opened
    /// to resume (at launch, or by the reader) and never played or moved keeps its row, so
    /// the library's Recently Read does not date it from the switch.
    @Test func aBookOpenedToResumeAndLeftAloneWritesNothingWhenReplaced() async throws {
        let harness = Harness()
        harness.text.add(
            bookID: "other", metadata: BookMetadata(title: "另一本"), chapters: [Fixture.chapter(0, paragraphs: [2])])
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        try await harness.coordinator.open(bookID: "other", at: .resume)
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.saves.isEmpty)

        // Moved there, it is written once, by the move; replacing it adds nothing.
        let chapter = await harness.chapter(0)
        try await harness.coordinator.seek(to: TextPosition(chapterIndex: 0, utf16Offset: chapter.sentences[3].sentence.range.lowerBound))
        try await harness.coordinator.open(bookID: "other", at: .resume)
        await harness.coordinator.positionWriter.flushed()
        let moved = StoredListeningPosition(
            position: TextPosition(chapterIndex: 0, utf16Offset: chapter.sentences[3].sentence.range.lowerBound),
            chapterTextHash: chapter.textHash)
        #expect(harness.positions.saves == [moved])
    }

    /// A book opened at a chapter or a place (Siri, 从这里朗读) has that place written when
    /// another replaces it, played or not.
    @Test func aBookOpenedElsewhereHasItsPlaceWrittenWhenReplaced() async throws {
        let harness = Harness(chapters: [Fixture.chapter(0, paragraphs: [2]), Fixture.chapter(1, paragraphs: [3])])
        harness.text.add(
            bookID: "other", metadata: BookMetadata(title: "另一本"), chapters: [Fixture.chapter(0, paragraphs: [2])])
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .chapter(1))
        try await harness.coordinator.open(bookID: "other", at: .resume)
        await harness.coordinator.positionWriter.flushed()
        let chapter = await harness.chapter(1)
        #expect(harness.positions.saves == [
            StoredListeningPosition(position: TextPosition(chapterIndex: 1, utf16Offset: 0), chapterTextHash: chapter.textHash),
        ])
    }

    @Test func anUnknownBookAndNoBookAreErrors() async {
        let harness = Harness()
        await harness.start()
        await #expect(throws: PlaybackError.noBookOpen) { try await harness.coordinator.play() }
        await #expect(throws: PlaybackError.bookUnavailable(.unknownBook)) {
            try await harness.coordinator.open(bookID: "nope")
        }
        #expect(harness.coordinator.snapshot.lastError == .bookUnavailable(.unknownBook))
    }

    @Test func playActivatesTheSessionStartsAndChecksTheRendererThenQueues() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<3, 3..<6])
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID)
        harness.log.clear()
        harness.scheduler.clear()

        let started = try await harness.coordinator.play()
        await harness.settle()

        #expect(started == .cloudAudio)
        let order = harness.log.all.filter { ["session.activate", "renderer.prepare", "renderer.play", "renderer.enqueue"].contains($0) }
        #expect(order.prefix(4) == ["session.activate", "renderer.prepare", "renderer.play", "renderer.enqueue"])
        #expect(harness.scheduler.triggers == [.playbackCommand(startsPlayback: true)])
        #expect(harness.coordinator.snapshot.state == .loading)
        #expect(harness.scheduler.lastDemand?.activity == .playing)

        await harness.play(item: 0)
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.nowPlaying.infos.last?.state == .playing)
        #expect(harness.nowPlaying.infos.last?.rate == 1)
    }

    @Test func playCommitsToWaitingForTheCloudAtOnce() async throws {
        // Nothing stored: committed to waiting for the cloud, with no time passing.
        let waiting = Harness()
        await waiting.start()
        #expect(try await waiting.openAndPlay() == .waitingForCloud)
        #expect(waiting.clock.now() == 100)
        #expect(waiting.coordinator.snapshot.state == .waitingForNetwork)
    }

    @Test func playCommitsWhileTheOnDeviceVoiceStillRenders() async throws {
        // Only the on-device voice can speak, and its render takes its time: play returns
        // while the render is still under way.
        let local = Harness()
        local.voices.hold(true)
        local.setAudio(Fixture.audio(await local.chapter(0), localOnly: [0..<6]))
        await local.start()
        try await local.coordinator.open(bookID: Fixture.bookID)
        #expect(try await local.coordinator.play() == .onDeviceVoice)
        #expect(local.clock.now() == 100)
        await local.waitUntil { local.voices.heldCount == 1 }
        #expect(local.voices.heldCount == 1)
        local.voices.hold(false)
        local.voices.release()
        await local.settle()
        #expect(local.renderer.items.count == 1)
    }

    @Test func aSessionThatWillNotActivateLeavesPlaybackPaused() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID)
        harness.session.fail(with: .activationFailed(code: 561_017_449))
        await #expect(throws: PlaybackError.sessionActivationFailed(code: 561_017_449)) {
            try await harness.coordinator.play()
        }
        #expect(!harness.renderer.calls.contains(.play))
        #expect(harness.renderer.items.isEmpty)
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.coordinator.snapshot.lastError == .sessionActivationFailed(code: 561_017_449))
        #expect(harness.lifecycleEvents.contains(.sessionActivationFailed))

        // The next command that succeeds clears the error.
        harness.session.fail(with: nil)
        _ = try await harness.coordinator.play()
        #expect(harness.coordinator.snapshot.lastError == nil)
    }

    @Test func anEngineThatIsNotRunningAfterPlayLeavesPlaybackPaused() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<6])
        harness.renderer.setRunsAfterPlay(false)
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID)
        await #expect(throws: PlaybackError.renderer(.engineStartFailed(code: PlaybackCoordinator.engineNotRunningCode))) {
            try await harness.coordinator.play()
        }
        #expect(harness.renderer.calls.last == .pause)
        #expect(harness.renderer.items.isEmpty)
        #expect(harness.coordinator.snapshot.state == .paused)

        harness.renderer.setRunsAfterPlay(true)
        harness.renderer.failPlay(with: .engineStartFailed(code: -50))
        await #expect(throws: PlaybackError.renderer(.engineStartFailed(code: -50))) {
            try await harness.coordinator.play()
        }
        #expect(harness.lifecycleEvents.filter { $0 == .engineStartFailed }.count == 2)
    }

    @Test func playTwiceQueuesOnce() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<3, 3..<6])
        await harness.start()
        _ = try await harness.openAndPlay()
        let enqueued = harness.renderer.items.count
        #expect(try await harness.coordinator.play() == .cloudAudio)
        await harness.settle()
        #expect(harness.renderer.items.count == enqueued)
        #expect(harness.session.activations == 1)
    }

    @Test func noCloudAndNoOnDeviceVoiceIsAnError() async throws {
        let harness = Harness()
        harness.voices.setVoices([])
        await harness.start(link: LinkStatus(outlook: .unavailable(.noConfig)))
        try await harness.coordinator.open(bookID: Fixture.bookID)
        await #expect(throws: PlaybackError.noVoiceAvailable) { try await harness.coordinator.play() }
        #expect(harness.session.activations == 0)
    }

    @Test func theSnapshotStreamStartsWithTheCurrentOne() async throws {
        let harness = Harness()
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID)
        var stream = harness.coordinator.snapshots().makeAsyncIterator()
        let first = await stream.next()
        #expect(first == harness.coordinator.snapshot)
        #expect(first?.state == .paused)
    }

    @Test func aChapterWhoseTextCannotBeReadIsAnError() async throws {
        let harness = Harness(chapters: [Fixture.chapter(0, paragraphs: [2]), Fixture.chapter(1, paragraphs: [2])])
        await harness.store(chapter: 0, [0..<2])
        await harness.start()
        harness.bookText.breakChapter(1)
        await #expect(throws: PlaybackError.bookUnavailable(.textUnavailable)) {
            try await harness.coordinator.open(bookID: Fixture.bookID, at: .chapter(1))
        }
        // Opened, then the text went missing and new rules made it be read again.
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .chapter(0))
        harness.bookText.breakChapter(0)
        harness.text.setRules([ReplacementRule(pattern: "文字", replacement: "字句")], bookID: Fixture.bookID)
        await harness.waitUntil { harness.coordinator.book?.chapters[0] == nil }
        await harness.settle()
        await #expect(throws: PlaybackError.bookUnavailable(.textUnavailable)) { try await harness.coordinator.play() }
        #expect(harness.session.activations == 0)
        #expect(harness.coordinator.snapshot.lastError == .bookUnavailable(.textUnavailable))

        // Reached while playing on: playback pauses and says why.
        let playing = Harness(chapters: [Fixture.chapter(0, paragraphs: [2]), Fixture.chapter(1, paragraphs: [2])])
        await playing.store(chapter: 0, [0..<2])
        await playing.start()
        try await playing.coordinator.open(bookID: Fixture.bookID)
        playing.bookText.breakChapter(1)
        _ = try await playing.coordinator.play()
        await playing.settle()
        await playing.play(item: 0)
        await playing.deliver(.finished(playing.queue[0].id))
        #expect(playing.coordinator.snapshot.state == .paused)
        #expect(playing.coordinator.snapshot.lastError == .bookUnavailable(.textUnavailable))

        // The same for a catalog that can't be read: the error says so, not "import again".
        let storage = Harness(chapters: [Fixture.chapter(0, paragraphs: [2]), Fixture.chapter(1, paragraphs: [2])])
        await storage.store(chapter: 0, [0..<2])
        await storage.start()
        try await storage.coordinator.open(bookID: Fixture.bookID)
        storage.bookText.breakChapter(1, with: .storage)
        _ = try await storage.coordinator.play()
        await storage.settle()
        await storage.play(item: 0)
        await storage.deliver(.finished(storage.queue[0].id))
        #expect(storage.coordinator.snapshot.state == .paused)
        #expect(storage.coordinator.snapshot.lastError == .bookUnavailable(.storage))
    }

    /// The open book was imported again and its new text can't be read: playback of the
    /// old text stops, paused, and says why.
    @Test func aReplacedBookWhoseTextCannotBeReadPausesWithTheError() async throws {
        let harness = Harness(chapters: [Fixture.chapter(0, paragraphs: [2])])
        await harness.store(chapter: 0, [0..<2])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        harness.bookText.breakChapter(0, with: .storage)
        await harness.coordinator.handleTextChange(.bookReplaced(bookID: Fixture.bookID))
        await harness.settle()
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.coordinator.snapshot.lastError == .bookUnavailable(.storage))
        #expect(harness.queue.isEmpty)
        #expect(harness.coordinator.book?.chapters.isEmpty == true)
    }
}
