import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// requests-10b/10c, decision 68: the app's Stop clears the listening position; a book with
/// none ("a placeholder") sits at the reading progress, writes nothing, shows no Now Playing
/// and ignores remote plays and moves; a play gives it one once audio starts.
@MainActor @Suite struct StopListeningTests {
    static let other = "other book"

    private func twoChapters() -> Harness {
        Harness(chapters: [Fixture.chapter(0, paragraphs: [3, 3]), Fixture.chapter(1, paragraphs: [3, 3])])
    }

    /// Sentence `index` of chapter `chapter` as stored, with the chapter's real hash.
    private func stored(_ harness: Harness, _ chapter: Int, _ index: Int) async -> StoredListeningPosition {
        let prepared = await harness.chapter(chapter)
        return StoredListeningPosition(
            position: TextPosition(chapterIndex: chapter, utf16Offset: prepared.sentences[index].sentence.range.lowerBound),
            chapterTextHash: prepared.textHash)
    }

    private func stop(
        _ harness: Harness, bookID: String = Fixture.bookID, readerPlace: TextPosition? = nil,
        from place: ListeningStopPlace = .fullPlayer
    ) async {
        await harness.coordinator.stopListening(bookID: bookID, readerPlace: readerPlace, from: place)
        await harness.settle()
        await harness.coordinator.positionWriter.flushed()
    }

    @Test func stopReleasesTheSessionClearsNowPlayingAndThePosition() async throws {
        let harness = twoChapters()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay(at: .bookStart)
        await harness.play(item: 0)
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.listening[Fixture.bookID] != nil)
        let clearsBefore = harness.nowPlaying.clearCount

        await stop(harness, from: .miniPlayer)
        #expect(harness.session.deactivations == 1)
        #expect(harness.nowPlaying.clearCount == clearsBefore + 1)
        #expect(harness.positions.listening[Fixture.bookID] == nil)
        #expect(harness.coordinator.snapshot.book?.bookID == Fixture.bookID)
        #expect(!harness.coordinator.snapshot.hasListeningPosition)
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.scheduler.lastDemand?.activity == .idle)
        #expect(harness.tasks.held.isEmpty)
        let cleared = harness.diagnostics.events.compactMap { event -> LifecycleDiagnostic? in
            if case .lifecycle(let lifecycle) = event, lifecycle.event == .listeningCleared { return lifecycle }
            return nil
        }
        #expect(cleared.map(\.code) == [2])
        #expect(harness.lifecycleEvents.contains(.sessionDeactivated))
        // Nothing more is published or written for it.
        let published = harness.nowPlaying.infos.count
        await harness.advance(by: 30)
        #expect(harness.nowPlaying.infos.count == published)
    }

    @Test func theSleepTimerGoes() async throws {
        let harness = twoChapters()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay(at: .bookStart)
        await harness.coordinator.setSleepTimer(.minutes(15))
        #expect(harness.coordinator.snapshot.sleepTimer != nil)
        await stop(harness)
        #expect(harness.coordinator.snapshot.sleepTimer == nil)
        #expect(harness.coordinator.snapshot.notice == nil)
    }

    @Test func theReadingPlaceFollowsTheRule() async throws {
        // A reader shows the book: its place.
        do {
            let harness = twoChapters()
            await harness.start()
            try await harness.coordinator.open(bookID: Fixture.bookID, at: .bookStart)
            let place = TextPosition(chapterIndex: 1, utf16Offset: (await stored(harness, 1, 3)).position.utf16Offset + 1)
            await stop(harness, readerPlace: place, from: .reader)
            #expect(harness.positions.clears.last?.reading?.position == place)
            #expect(harness.coordinator.snapshot.chapterIndex == 1)
            #expect(harness.highlighted == harness.sentence(1, 3))
        }
        // None, the listening position newer: where listening stopped.
        do {
            let harness = twoChapters()
            let reading = await stored(harness, 1, 3)
            harness.positions.setReading(reading.position, hash: reading.chapterTextHash, bookID: Fixture.bookID)
            harness.positions.set(await stored(harness, 0, 2), bookID: Fixture.bookID)
            await harness.start()
            try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
            await stop(harness)
            #expect(harness.positions.clears.last?.reading?.position == (await stored(harness, 0, 2)).position)
            #expect(harness.coordinator.snapshot.chapterIndex == 0)
            #expect(harness.highlighted == harness.sentence(0, 2))
        }
        // Read elsewhere since: nothing written, the playhead at the reading position.
        do {
            let harness = twoChapters()
            harness.positions.set(await stored(harness, 0, 2), bookID: Fixture.bookID)
            let reading = await stored(harness, 1, 3)
            harness.positions.setReading(reading.position, hash: reading.chapterTextHash, bookID: Fixture.bookID)
            await harness.start()
            try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
            await stop(harness)
            #expect(harness.positions.clears.count == 1)
            #expect(harness.positions.clears.last?.reading == nil)
            #expect(harness.positions.readingPosition(bookID: Fixture.bookID)?.stored == reading)
            #expect(harness.coordinator.snapshot.chapterIndex == 1)
            #expect(harness.highlighted == harness.sentence(1, 3))
        }
    }

    /// C12: Stop reads and decides inside the gate; a Play given meanwhile runs after it, from
    /// the reading place.
    @Test func aPlayGivenDuringStopRunsAfterIt() async throws {
        let harness = twoChapters()
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .bookStart)
        await harness.coordinator.positionWriter.flushed()
        let place = (await stored(harness, 1, 3)).position
        harness.positions.holdPositions()
        let stopping = Task { await harness.coordinator.stopListening(bookID: Fixture.bookID, readerPlace: place, from: .reader) }
        while harness.positions.heldPositionReads == 0 { try await Task.sleep(for: .milliseconds(1)) }
        let playing = Task { try await harness.coordinator.play() }
        try await Task.sleep(for: .milliseconds(20))
        #expect(harness.coordinator.lifecycle.phase != .playing)
        harness.positions.releasePositions()
        await stopping.value
        _ = try await playing.value
        await harness.settle()
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.coordinator.lifecycle.phase == .playing)
        #expect(harness.highlighted == harness.sentence(1, 3))
        #expect(harness.coordinator.snapshot.hasListeningPosition)
        #expect(harness.positions.clears.count == 1)
        #expect(harness.positions.listening[Fixture.bookID]?.position == place)
    }

    @Test func playAfterStopStartsAtTheReadingPlaceAndMakesAPositionOnceAudioStarts() async throws {
        let harness = twoChapters()
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .bookStart)
        let place = (await stored(harness, 1, 3)).position
        await stop(harness, readerPlace: place, from: .reader)
        let saves = harness.positions.saves.count
        try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(1, 3))
        #expect(harness.coordinator.snapshot.hasListeningPosition)
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.saves.count == saves + 1)
        #expect(harness.positions.listening[Fixture.bookID]?.position == place)
        // Now Playing shows again.
        #expect(harness.nowPlaying.infos.last?.bookID == Fixture.bookID)
    }

    @Test func aPauseRightAfterThePlayKeepsIt() async throws {
        let harness = twoChapters()
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .bookStart)
        await stop(harness)
        try await harness.coordinator.play()
        await harness.coordinator.pause()
        await harness.settle()
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.coordinator.snapshot.hasListeningPosition)
        #expect(harness.positions.listening[Fixture.bookID] != nil)
    }

    /// C16: a play that fails makes no listening position.
    @Test func aFailedPlayAfterStopMakesNoPosition() async throws {
        let harness = twoChapters()
        harness.voices.setVoices([])
        await harness.start(link: LinkStatus(outlook: .unavailable(.noConfig)))
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .bookStart)
        await stop(harness, readerPlace: (await stored(harness, 1, 3)).position)
        await #expect(throws: PlaybackError.noVoiceAvailable) { try await harness.coordinator.play() }
        await harness.settle()
        await harness.coordinator.positionWriter.flushed()
        #expect(!harness.coordinator.snapshot.hasListeningPosition)
        #expect(harness.positions.listening[Fixture.bookID] == nil)
    }

    /// C17: a chosen place is the listening position at once; a resume with nothing stored
    /// writes nothing.
    @Test func openingAtAChapterOrAPlaceWritesTheListeningPosition() async throws {
        for start in [OpenPosition.chapter(1), .text(TextPosition(chapterIndex: 1, utf16Offset: 3)), .bookStart, .chapterStart] {
            let harness = twoChapters()
            await harness.start()
            try await harness.coordinator.open(bookID: Fixture.bookID, at: start)
            guard case .position? = harness.coordinator.positionWriter.latest(bookID: Fixture.bookID) else {
                Issue.record("\(start): nothing handed to the writer")
                continue
            }
        }
        let harness = twoChapters()
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        #expect(harness.coordinator.positionWriter.latest(bookID: Fixture.bookID) == nil)
    }

    @Test func stoppingAnotherBookOnlyClearsItsStoredPosition() async throws {
        let harness = twoChapters()
        harness.text.add(
            bookID: Self.other, metadata: BookMetadata(title: "另一本", author: nil, language: "zh-CN"),
            chapters: [Fixture.chapter(0, paragraphs: [3])])
        harness.positions.set(
            StoredListeningPosition(position: TextPosition(chapterIndex: 0, utf16Offset: 0), chapterTextHash: "h"),
            bookID: Self.other)
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay(at: .bookStart)
        await harness.play(item: 0)
        await stop(harness, bookID: Self.other)
        #expect(harness.positions.listening[Self.other] == nil)
        #expect(harness.positions.listening[Fixture.bookID] != nil)
        #expect(harness.positions.clears.map(\.bookID) == [Self.other])
        #expect(harness.coordinator.lifecycle.phase == .playing)
        #expect(harness.session.deactivations == 0)
        #expect(harness.coordinator.snapshot.hasListeningPosition)
    }

    @Test func aRemoteStopKeepsThePosition() async throws {
        let harness = twoChapters()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay(at: .bookStart)
        await harness.play(item: 0)
        await harness.coordinator.handle(.remoteCommand(.stop))
        await harness.settle()
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.session.deactivations == 1)
        #expect(harness.coordinator.snapshot.hasListeningPosition)
        #expect(harness.positions.listening[Fixture.bookID] != nil)
        #expect(harness.positions.clears.isEmpty)
    }

    @Test func aRemoteStopOfAPlaceholderWritesNothing() async throws {
        let harness = twoChapters()
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        await harness.coordinator.handle(.remoteCommand(.stop))
        await harness.settle()
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.saves.isEmpty)
        #expect(!harness.coordinator.snapshot.hasListeningPosition)
    }

    /// C9: a car connecting, or a tap on AirPods, never restarts a book the listener stopped.
    @Test func remotePlayAndMovesAreIgnoredForAPlaceholder() async throws {
        let harness = twoChapters()
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .bookStart)
        await stop(harness)
        let highlighted = harness.highlighted
        for command in [RemoteCommand.play, .togglePlayPause, .nextTrack, .previousTrack, .seekForward(.ended), .seekBackward(.ended)] {
            await harness.coordinator.handle(.remoteCommand(command))
        }
        await harness.settle()
        #expect(harness.coordinator.lifecycle.phase == .stopped)
        #expect(harness.session.activations == 0)
        #expect(harness.highlighted == highlighted)
        #expect(harness.lifecycleEvents.filter { $0 == .remoteCommandIgnored }.count == 6)
        #expect(!harness.coordinator.snapshot.hasListeningPosition)
        // Pause and a speed change are carried out.
        await harness.coordinator.handle(.remoteCommand(.pause))
        await harness.coordinator.handle(.remoteCommand(.changePlaybackRate(1.5)))
        #expect(harness.coordinator.snapshot.rate == 1.5)
        #expect(harness.lifecycleEvents.filter { $0 == .remoteCommandIgnored }.count == 6)
        // A book with a listening position plays.
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .bookStart)
        await harness.coordinator.handle(.remoteCommand(.play))
        await harness.settle()
        #expect(harness.coordinator.lifecycle.phase == .playing)
    }

    /// C13: after Stop the open book sits where the reader is.
    @Test func thePlaceholderFollowsTheReadersPlace() async throws {
        let harness = twoChapters()
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .bookStart)
        await stop(harness)
        let saves = harness.positions.saves.count
        harness.coordinator.setReadingPlace((await stored(harness, 1, 2)).position, bookID: Fixture.bookID)
        await harness.coordinator.placeAtReadingPlace()
        #expect(harness.coordinator.snapshot.chapterIndex == 1)
        #expect(harness.highlighted == harness.sentence(1, 2))
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.saves.count == saves)
        // Not for a book with a listening position.
        try await harness.coordinator.play()
        await harness.coordinator.pause()
        harness.coordinator.setReadingPlace(TextPosition(chapterIndex: 0), bookID: Fixture.bookID)
        await harness.coordinator.placeAtReadingPlace()
        #expect(harness.highlighted == harness.sentence(1, 2))
    }

    /// C13: a step of a book with no listening position moves from the reader's place,
    /// wherever the reader went since the playhead was put there, and makes the listening
    /// position there, not near where Stop left it.
    @Test func aPlaceholdersStepMovesFromTheReadersPlace() async throws {
        let harness = twoChapters()
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .bookStart)
        await stop(harness, readerPlace: (await stored(harness, 0, 1)).position, from: .reader)
        #expect(harness.highlighted == harness.sentence(0, 1))
        // The reader reads on into chapter 1 under the player; nothing places the book there.
        harness.coordinator.setReadingPlace((await stored(harness, 1, 2)).position, bookID: Fixture.bookID)
        try await harness.coordinator.seek(SeekRequest(amount: 1, unit: .sentence, direction: .forward))
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(1, 3))
        #expect(harness.coordinator.snapshot.hasListeningPosition)
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.listening[Fixture.bookID]?.position == (await stored(harness, 1, 3)).position)
    }

    @Test func openingOverAPlaceholderWritesNothing() async throws {
        let harness = twoChapters()
        harness.text.add(
            bookID: Self.other, metadata: BookMetadata(title: "另一本", author: nil, language: "zh-CN"),
            chapters: [Fixture.chapter(0, paragraphs: [3])])
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        harness.coordinator.setReadingPlace((await stored(harness, 1, 2)).position, bookID: Fixture.bookID)
        await harness.coordinator.placeAtReadingPlace()
        try await harness.coordinator.open(bookID: Self.other, at: .resume)
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.saves.isEmpty)
    }

    /// A book with no listening position opens at its reading position, shows nothing on the
    /// lock screen, and takes away what the book before it showed there.
    @Test func aBookWithNoListeningPositionOpensAtItsReadingPosition() async throws {
        let harness = twoChapters()
        harness.text.add(
            bookID: Self.other, metadata: BookMetadata(title: "另一本", author: nil, language: "zh-CN"),
            chapters: [Fixture.chapter(0, paragraphs: [3])])
        let reading = await stored(harness, 1, 3)
        harness.positions.setReading(reading.position, hash: reading.chapterTextHash, bookID: Fixture.bookID)
        await harness.start()
        try await harness.coordinator.open(bookID: Self.other, at: .bookStart)
        #expect(harness.nowPlaying.infos.last?.bookID == Self.other)
        let clears = harness.nowPlaying.clearCount
        let published = harness.nowPlaying.infos.count
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        #expect(harness.highlighted == harness.sentence(1, 3))
        #expect(!harness.coordinator.snapshot.hasListeningPosition)
        #expect(harness.nowPlaying.clearCount == clears + 1)
        #expect(harness.nowPlaying.infos.count == published)
    }

    @Test func stopWhileWaitingOrOnTheOnDeviceVoiceDropsTheQueue() async throws {
        // Waiting for the network: nothing stored.
        do {
            let harness = twoChapters()
            await harness.start()
            _ = try await harness.openAndPlay(at: .bookStart)
            #expect(harness.coordinator.snapshot.state != .paused)
            await stop(harness)
            #expect(harness.coordinator.queue.isEmpty)
            #expect(harness.coordinator.waitingSince == nil)
            #expect(harness.coordinator.snapshot.state == .paused)
        }
        // The on-device voice: no cloud can come.
        do {
            let harness = twoChapters()
            await harness.start(link: LinkStatus(outlook: .unavailable(.noConfig)))
            _ = try await harness.openAndPlay(at: .bookStart)
            await stop(harness)
            #expect(harness.coordinator.queue.isEmpty)
            #expect(harness.coordinator.speech.pending == nil)
            #expect(harness.coordinator.snapshot.state == .paused)
        }
    }

    /// A resume the system refused with `'!pla'`, being tried again: Stop ends the retries
    /// and the interruption's claim.
    @Test func stopDuringAnActivationRetryEndsIt() async throws {
        let harness = try await CoordinatorLifecycleTests.playing()
        await harness.coordinator.handle(.interruptionBegan())
        harness.session.fail(with: .activationFailed(code: PlaybackCoordinator.cannotStartPlayingCode))
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        await harness.settle()
        #expect(harness.coordinator.activationRetry != nil)
        await stop(harness)
        #expect(harness.coordinator.activationRetry == nil)
        #expect(harness.coordinator.lifecycle.phase == .stopped)
        #expect(harness.tasks.held.isEmpty)
        #expect(!harness.coordinator.snapshot.hasListeningPosition)
        #expect(harness.lifecycleEvents.contains(.activationRetryCanceled))
    }

    @Test func stopIsRecorded() async throws {
        let harness = twoChapters()
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .bookStart)
        for place in ListeningStopPlace.allCases { await stop(harness, from: place) }
        let codes = harness.diagnostics.events.compactMap { event -> Int? in
            if case .lifecycle(let lifecycle) = event, lifecycle.event == .listeningCleared { return lifecycle.code }
            return nil
        }
        #expect(codes == [1, 2, 3, 4])
    }
}
