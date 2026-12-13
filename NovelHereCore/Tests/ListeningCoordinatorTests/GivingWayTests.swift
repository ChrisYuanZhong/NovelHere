import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// What the release session's recheck of decision 121 found, each case as it was reproduced.
/// A chapter has no time limit, so a play waits for its chapter for as long as it takes, and
/// what the listener does meanwhile decides how that wait ends:
/// - a later command that takes its place (Pause, Stop, Close, an open, a move) ends it with
///   `PlaybackError.gaveWay`, which is no failure: no error is kept or shown;
/// - a second Play joins the wait instead of starting it over;
/// - the reader coming to rest does not end it;
/// - the players go on showing a sentence and times that follow the playhead after a rule
///   saved while listening, and a slow chapter does not stop the place from following the
///   reader.
@MainActor @Suite(.timeLimit(.minutes(1))) struct GivingWayTests {
    /// Two chapters of six sentences; the sign comes after 20 ms and is long after 150.
    private func twoChapters(grace: Duration = .milliseconds(20)) -> Harness {
        let harness = Harness(chapters: [Fixture.chapter(0, paragraphs: [3, 3]), Fixture.chapter(1, paragraphs: [3, 3])])
        harness.coordinator.chapterReadGrace = grace
        harness.coordinator.chapterWaitShownAfter = .milliseconds(20)
        harness.coordinator.chapterWaitLongAfter = .milliseconds(150)
        return harness
    }

    /// Paused in chapter 0, which is stored whole; then a pronunciation rule that does not
    /// end is saved (nothing is read for it while paused).
    private func pausedUnderARuleThatDoesNotEnd(_ harness: Harness) async throws {
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay(at: .bookStart)
        await harness.play(item: 0, atSeconds: 3)
        await harness.coordinator.pause()
        await harness.settle()
        harness.text.holdChapters(ofBook: Fixture.bookID)
        await harness.coordinator.handleTextChange(.rulesChanged(bookID: Fixture.bookID))
        await harness.settle()
        #expect(harness.text.heldChapterCalls == 0)
    }

    /// Set by a task when it is through, for a check that it does not hang.
    @MainActor private final class Flag {
        var isSet = false
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(10)
        while !condition(), clock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
    }

    /// Waits for the long sign (at most ten seconds).
    private func longSign(_ harness: Harness) async throws -> ChapterWait? {
        try await waitFor { harness.coordinator.snapshot.chapterWait?.isLong == true }
        return harness.coordinator.snapshot.chapterWait
    }

    /// What a snapshot says of the wait, the state and the error.
    private struct Said: Equatable, CustomStringConvertible {
        var waits: Bool
        var state: PlayState
        var error: PlaybackError?

        init(_ snapshot: NowPlayingSnapshot) {
            waits = snapshot.chapterWait != nil
            state = snapshot.state
            error = snapshot.lastError
        }

        var description: String { "\(waits ? "wait" : "no wait") \(state) \(error.map { "\($0)" } ?? "no error")" }
    }

    /// Every snapshot from now on, none merged away, until the task is canceled.
    private func recording(_ harness: Harness) -> Task<[Said], Never> {
        let stream = harness.coordinator.everySnapshot()
        return Task {
            var seen: [Said] = []
            for await snapshot in stream { seen.append(Said(snapshot)) }
            return seen
        }
    }

    private func result(of play: @escaping @MainActor () async throws(PlaybackError) -> Void) -> Task<PlaybackError?, Never> {
        Task {
            do throws(PlaybackError) {
                try await play()
                return nil
            } catch {
                return error
            }
        }
    }

    // MARK: - A later command takes the play's place (finding 1)

    enum Takeover: CaseIterable {
        case pause, stop, stopListening, closeBook, remotePause, remoteStop, openAnotherBook, seek
    }

    /// The release session's case: Play waits for its chapter, then the listener taps Stop
    /// (or Pause, or opens another book). The play ended because of the listener's own later
    /// command: it throws `.gaveWay`, which no caller shows, and no snapshot carries an error.
    /// Before, it threw `.replacementsUnfinished`, the reader raised "Couldn't Start
    /// Listening" over the Stop, and the players showed the text until the next command.
    @Test(arguments: Takeover.allCases)
    func aPlayThatGaveWayToALaterCommandIsNoFailure(_ takeover: Takeover) async throws {
        let harness = twoChapters()
        harness.text.add(
            bookID: "other", metadata: BookMetadata(title: "另一本", author: nil, language: "zh-CN"),
            chapters: [Fixture.chapter(0, paragraphs: [2])])
        try await pausedUnderARuleThatDoesNotEnd(harness)
        let coordinator = harness.coordinator!
        let record = recording(harness)
        let playing = result { () async throws(PlaybackError) in _ = try await coordinator.play() }
        #expect(try await longSign(harness) != nil)

        switch takeover {
        case .pause: await coordinator.pause()
        case .stop: await coordinator.stop()
        case .stopListening: await coordinator.stopListening(bookID: Fixture.bookID, readerPlace: nil, from: .reader)
        case .closeBook: await coordinator.closeBook()
        case .remotePause: await coordinator.handle(.remoteCommand(.pause))
        case .remoteStop: await coordinator.handle(.remoteCommand(.stop))
        case .openAnotherBook: try await coordinator.open(bookID: "other", at: .bookStart)
        case .seek:
            // The move waits for the same chapter: ended by a Pause in its turn.
            let moving = result { () async throws(PlaybackError) in
                try await coordinator.seek(to: TextPosition(chapterIndex: 0, utf16Offset: 0))
            }
            try await waitFor { harness.text.leftChapterUrgencies.count == 1 }
            try await waitFor { harness.text.heldChapterCalls == 1 }
            await coordinator.pause()
            #expect(await moving.value == .gaveWay)
        }
        #expect(await playing.value == .gaveWay)
        await harness.settle()
        #expect(harness.coordinator.lastError == nil)
        #expect(harness.coordinator.snapshot.lastError == nil)
        #expect(harness.coordinator.snapshot.chapterWait == nil)
        #expect(harness.text.heldChapterCalls == 0)
        try await Task.sleep(for: .milliseconds(50))
        record.cancel()
        let seen = await record.value
        #expect(seen.allSatisfy { $0.error == nil }, "\(seen)")
        harness.text.releaseChapters(ofBook: Fixture.bookID)
    }

    /// A speed set while a play waits is no command about what plays: it must not wait for
    /// the chapter, so the play's read gives way to it, and the play says why it did not
    /// start. That is a failure the listener is told about, as before.
    @Test func aPlayEndedByAChangeThatTakesNoPlaceSaysWhy() async throws {
        let harness = twoChapters()
        try await pausedUnderARuleThatDoesNotEnd(harness)
        let coordinator = harness.coordinator!
        let playing = result { () async throws(PlaybackError) in _ = try await coordinator.play() }
        #expect(try await longSign(harness) != nil)
        await coordinator.setSleepTimer(.minutes(10))
        #expect(await playing.value == .bookUnavailable(.replacementsUnfinished))
        harness.text.releaseChapters(ofBook: Fixture.bookID)
    }

    /// The same for a remote play (the lock screen's): given way to a Pause, it sets no
    /// error and records no failed command.
    @Test func aRemotePlayThatGaveWayIsNoFailure() async throws {
        let harness = twoChapters()
        try await pausedUnderARuleThatDoesNotEnd(harness)
        let coordinator = harness.coordinator!
        let record = recording(harness)
        let playing = Task { await coordinator.handle(.remoteCommand(.play)) }
        #expect(try await longSign(harness) != nil)
        await coordinator.pause()
        await playing.value
        await harness.settle()
        #expect(harness.coordinator.snapshot.lastError == nil)
        #expect(!harness.lifecycleEvents.contains(.remoteCommandFailed))
        try await Task.sleep(for: .milliseconds(50))
        record.cancel()
        let seen = await record.value
        #expect(seen.allSatisfy { $0.error == nil }, "\(seen)")
        harness.text.releaseChapters(ofBook: Fixture.bookID)
    }

    /// While playing, the next chapter's read gives way to a Pause: playback pauses because
    /// the listener paused, and no error is shown for the chapter in between.
    @Test func theQueuesReadGivingWayToAPauseShowsNoError() async throws {
        let harness = twoChapters()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay(at: .bookStart)
        await harness.play(item: 0, atSeconds: 1)
        await harness.settle()
        harness.text.holdChapters(ofBook: Fixture.bookID)
        let coordinator = harness.coordinator!
        let record = recording(harness)
        let changed = Task { await coordinator.handleTextChange(.rulesChanged(bookID: Fixture.bookID)) }
        try await waitFor { harness.text.heldChapterCalls == 1 }
        try await Task.sleep(for: .milliseconds(60))
        await coordinator.pause()
        await changed.value
        await harness.settle()
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.coordinator.snapshot.lastError == nil)
        try await Task.sleep(for: .milliseconds(50))
        record.cancel()
        let seen = await record.value
        #expect(seen.allSatisfy { $0.error == nil }, "\(seen)")
        harness.text.releaseChapters(ofBook: Fixture.bookID)
    }

    // MARK: - A second Play joins the wait (finding 4)

    enum SecondPlay: CaseIterable {
        case play, toggle, remotePlay, remoteToggle
    }

    /// The release session's case: the button keeps its play symbol during the wait, so the
    /// listener taps Play again. The second Play joins the first one's wait: the chapter's
    /// read is not ended and started over, the first Play does not fail, and the snapshots
    /// go from the wait to playing with no error and no "Paused" in between. Before: wait,
    /// paused with the first Play's error, wait with that error, playing.
    @Test(arguments: SecondPlay.allCases)
    func aSecondPlayJoinsTheWait(_ second: SecondPlay) async throws {
        let harness = twoChapters(grace: .milliseconds(40))
        try await pausedUnderARuleThatDoesNotEnd(harness)
        let coordinator = harness.coordinator!
        let record = recording(harness)
        let first = result { () async throws(PlaybackError) in _ = try await coordinator.play() }
        #expect(try await longSign(harness) != nil)
        #expect(harness.text.heldChapterCalls == 1)

        let again = result { () async throws(PlaybackError) in
            switch second {
            case .play: _ = try await coordinator.play()
            case .toggle: try await coordinator.togglePlayPause()
            case .remotePlay: await coordinator.handle(.remoteCommand(.play))
            case .remoteToggle: await coordinator.handle(.remoteCommand(.togglePlayPause))
            }
        }
        // Many times the grace: the first Play's read is still the one waited for.
        try await Task.sleep(for: .milliseconds(300))
        #expect(harness.text.heldChapterCalls == 1)
        #expect(harness.text.leftChapterUrgencies.isEmpty)
        #expect(harness.coordinator.snapshot.chapterWait?.isLong == true)
        #expect(harness.coordinator.snapshot.lastError == nil)

        harness.text.releaseChapters(ofBook: Fixture.bookID)
        #expect(await first.value == nil)
        #expect(await again.value == nil)
        await harness.settle()
        // The second one played too: a toggle given while a play waits is a play, and does
        // not pause what the first one started.
        #expect(harness.coordinator.lifecycle.phase == .playing)
        #expect(harness.coordinator.snapshot.chapterWait == nil)
        try await Task.sleep(for: .milliseconds(50))
        record.cancel()
        let seen = await record.value
        #expect(seen.allSatisfy { $0.error == nil }, "\(seen)")
        // From the first sign on: the wait, then playback, never "Paused" without the sign.
        let fromTheSign = seen.drop { !$0.waits }
        #expect(!fromTheSign.isEmpty)
        #expect(fromTheSign.allSatisfy { $0.waits || $0.state != .paused }, "\(seen)")
    }

    /// A Pause given after a second Play ends both: the one that waited gives way to it,
    /// the one that joined does not start a read of its own ahead of the Pause, and nothing
    /// reads afterwards.
    @Test func aPauseEndsThePlayAndTheOneThatJoinedIt() async throws {
        let harness = twoChapters(grace: .milliseconds(40))
        try await pausedUnderARuleThatDoesNotEnd(harness)
        let coordinator = harness.coordinator!
        let record = recording(harness)
        let first = result { () async throws(PlaybackError) in _ = try await coordinator.play() }
        #expect(try await longSign(harness) != nil)
        let again = result { () async throws(PlaybackError) in _ = try await coordinator.play() }
        try await Task.sleep(for: .milliseconds(100))
        await coordinator.pause()
        #expect(await first.value == .gaveWay)
        #expect(await again.value == .gaveWay)
        await harness.settle()
        // One read was ended, the first Play's: the second Play read nothing.
        #expect(harness.text.leftChapterUrgencies.count == 1)
        #expect(harness.text.heldChapterCalls == 0)
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.coordinator.snapshot.chapterWait == nil)
        #expect(harness.coordinator.playsGiven == 0)
        try await Task.sleep(for: .milliseconds(50))
        record.cancel()
        let seen = await record.value
        #expect(seen.allSatisfy { $0.error == nil }, "\(seen)")
        harness.text.releaseChapters(ofBook: Fixture.bookID)
    }

    // MARK: - Pause ends a waiting play and keeps the place (fourth review)

    /// A paused book with a listening position; Play waits for its chapter under a rule
    /// that does not end. The snapshot says that a play waits (`isPlayWaiting`), by which
    /// the app's play buttons offer Pause; Pause ends the wait and the read behind it and
    /// leaves the book paused where it was, with its listening position. Before, the only
    /// control in the app that ended the wait was Stop, which takes the position with it
    /// (the play button kept Play, and a tap joined the wait).
    @Test func pauseEndsAWaitingPlayAndKeepsTheListeningPosition() async throws {
        let harness = twoChapters()
        try await pausedUnderARuleThatDoesNotEnd(harness)
        let coordinator = harness.coordinator!
        let before = coordinator.snapshot
        #expect(before.hasListeningPosition)
        #expect(before.activeBookID == Fixture.bookID)
        #expect(!before.isPlayWaiting)
        let playhead = coordinator.playhead
        let playing = result { () async throws(PlaybackError) in _ = try await coordinator.play() }
        #expect(try await longSign(harness) != nil)
        #expect(coordinator.snapshot.isPlayWaiting)
        #expect(coordinator.snapshot.state == .paused)
        // A second Play joins: still one play that waits, to the screens.
        let again = result { () async throws(PlaybackError) in _ = try await coordinator.play() }
        try await Task.sleep(for: .milliseconds(30))
        #expect(coordinator.snapshot.isPlayWaiting)

        await coordinator.pause()
        #expect(await playing.value == .gaveWay)
        #expect(await again.value == .gaveWay)
        await harness.settle()
        let after = coordinator.snapshot
        #expect(!after.isPlayWaiting)
        #expect(after.chapterWait == nil)
        #expect(after.state == .paused)
        #expect(after.lastError == nil)
        #expect(after.hasListeningPosition)
        #expect(after.activeBookID == Fixture.bookID)
        #expect(after.sentence == before.sentence)
        #expect(after.sentenceText == before.sentenceText)
        #expect(coordinator.playhead == playhead)
        // The read behind the wait was ended, and nothing reads afterwards.
        #expect(harness.text.leftChapterUrgencies.count == 1)
        #expect(harness.text.heldChapterCalls == 0)
        harness.text.releaseChapters(ofBook: Fixture.bookID)
    }

    /// Only a play's wait is one: a move in the paused book that waits for its chapter
    /// plays nothing, and the play buttons keep Play. A move that takes a waiting play's
    /// place keeps the sign of the wait, which is then no play's any more.
    @Test func aMoveThatWaitsIsNoPlayThatWaits() async throws {
        let harness = twoChapters(grace: .milliseconds(40))
        try await pausedUnderARuleThatDoesNotEnd(harness)
        let coordinator = harness.coordinator!
        let playing = result { () async throws(PlaybackError) in _ = try await coordinator.play() }
        #expect(try await longSign(harness) != nil)
        #expect(coordinator.snapshot.isPlayWaiting)
        let moving = result { () async throws(PlaybackError) in
            try await coordinator.seek(to: TextPosition(chapterIndex: 1, utf16Offset: 0))
        }
        #expect(await playing.value == .gaveWay)
        try await waitFor { !coordinator.snapshot.isPlayWaiting }
        #expect(!coordinator.snapshot.isPlayWaiting)
        #expect(coordinator.snapshot.chapterWait != nil)
        #expect(coordinator.playsGiven == 0)
        await coordinator.pause()
        #expect(await moving.value == .gaveWay)
        await harness.settle()
        #expect(coordinator.snapshot.chapterWait == nil)
        #expect(!coordinator.snapshot.isPlayWaiting)
        #expect(coordinator.snapshot.lastError == nil)
        harness.text.releaseChapters(ofBook: Fixture.bookID)
    }

    // MARK: - A toggle while audio is heard, an ignored command, a play that opens (fifth review)

    enum Toggle: CaseIterable {
        case toggle, remoteToggle
    }

    /// A rule that is slow on chapter 1 and not on chapter 0, whose audio is one item: the
    /// play starts the audio and goes on, still inside its command, to read chapter 1 for
    /// the queue, with no time limit. The listener then presses the headset's button to
    /// pause. The press is a Pause: the read gives way to it and playback pauses. Before, a
    /// toggle given while a play command was under way was always a play that joined it:
    /// it waited for chapter 1 without ending the read, and at its turn changed nothing,
    /// so the audio played on.
    @Test(arguments: Toggle.allCases)
    func aToggleWhileThePlayReadsAheadBehindItsAudioPauses(_ toggle: Toggle) async throws {
        let harness = twoChapters()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        let coordinator = harness.coordinator!
        try await coordinator.open(bookID: Fixture.bookID, at: .bookStart)
        await harness.settle()
        harness.text.holdChapters(ofBook: Fixture.bookID, from: 1)
        let playing = result { () async throws(PlaybackError) in _ = try await coordinator.play() }
        try await waitFor { harness.text.heldChapterCalls == 1 }
        // The audio has started, and the play command is still being carried out.
        #expect(coordinator.lifecycle.phase == .playing)
        #expect(coordinator.playsGiven == 1)
        #expect(harness.renderer.calls.contains(.play))
        try await Task.sleep(for: .milliseconds(60))

        let through = Flag()
        let toggling = Task {
            switch toggle {
            case .toggle: try? await coordinator.togglePlayPause()
            case .remoteToggle: await coordinator.handle(.remoteCommand(.togglePlayPause))
            }
            through.isSet = true
        }
        try await waitFor { through.isSet }
        #expect(through.isSet)
        if !through.isSet { harness.text.releaseChapters(ofBook: Fixture.bookID) }
        await toggling.value
        // The play had started: it did not fail, and nothing is shown for the chapter.
        #expect(await playing.value == nil)
        await harness.settle()
        #expect(coordinator.snapshot.state == .paused)
        #expect(coordinator.snapshot.lastError == nil)
        #expect(harness.text.leftChapterUrgencies.count == 1)
        #expect(harness.text.heldChapterCalls == 0)
        #expect(coordinator.playsGiven == 0)
        harness.text.releaseChapters(ofBook: Fixture.bookID)
    }

    enum Ignored: CaseIterable {
        case play, toggle, nextTrack

        var command: RemoteCommand {
            switch self {
            case .play: .play
            case .toggle: .togglePlayPause
            case .nextTrack: .nextTrack
            }
        }
    }

    /// A book stopped in the app (no listening position, not the active progress), then
    /// Play, which waits for its chapter. A car that connects sends Play, or the listener
    /// taps a headset: for such a book the command is ignored (`RemoteGate`). It does
    /// nothing, so it must not end the play either, nor wait with it. Before, it entered
    /// the gate as urgent work: the play's read gave way to it, and the play failed with
    /// "This chapter's replacements are still being applied" for a command that was then
    /// ignored.
    @Test(arguments: Ignored.allCases)
    func anIgnoredRemoteCommandDoesNotEndAPlayThatWaits(_ ignored: Ignored) async throws {
        let harness = twoChapters()
        try await pausedUnderARuleThatDoesNotEnd(harness)
        let coordinator = harness.coordinator!
        await coordinator.stopListening(bookID: Fixture.bookID, readerPlace: nil, from: .reader)
        await harness.settle()
        try await waitFor { harness.text.heldChapterCalls == 0 }
        #expect(coordinator.snapshot.activeBookID == nil)
        let left = harness.text.leftChapterUrgencies.count
        let playing = result { () async throws(PlaybackError) in _ = try await coordinator.play() }
        #expect(try await longSign(harness) != nil)
        #expect(harness.text.heldChapterCalls == 1)

        let through = Flag()
        let handling = Task {
            await coordinator.handle(.remoteCommand(ignored.command))
            through.isSet = true
        }
        try await waitFor { through.isSet }
        // It returned without the chapter, and the play still waits for its one read.
        #expect(through.isSet)
        try await Task.sleep(for: .milliseconds(100))
        #expect(harness.text.heldChapterCalls == 1)
        #expect(harness.text.leftChapterUrgencies.count == left)
        #expect(coordinator.snapshot.chapterWait?.isLong == true)
        #expect(coordinator.snapshot.lastError == nil)
        #expect(harness.lifecycleEvents.contains(.remoteCommandIgnored))

        harness.text.releaseChapters(ofBook: Fixture.bookID)
        await handling.value
        #expect(await playing.value == nil)
        await harness.settle()
        #expect(coordinator.lifecycle.phase == .playing)
        #expect(coordinator.snapshot.lastError == nil)
        #expect(!harness.lifecycleEvents.contains(.remoteCommandFailed))
    }

    /// The reader's Play of a book that is not open for listening yet, as one command
    /// (`play(bookID:at:)`): it waits for the chapter the open reads, and the snapshot says
    /// that a play waits, by which the play buttons offer Pause. A second Play joins the
    /// wait, and Pause ends it with nothing opened and the book's stored listening position
    /// as it was. Before, the reader gave an open and then a play: during the open's wait
    /// no play was given, so no button offered Pause, the only control that ended the wait
    /// was Stop, which deletes the stored position, and a second Play gave another open,
    /// which ended the first one's read and started the wait over.
    @Test func aPlayThatOpensItsBookIsAPlayThatWaits() async throws {
        let harness = twoChapters(grace: .milliseconds(40))
        await harness.start()
        let stored = StoredListeningPosition(
            position: TextPosition(chapterIndex: 1, utf16Offset: 0), chapterTextHash: (await harness.chapter(1)).textHash)
        harness.positions.set(stored, bookID: Fixture.bookID)
        harness.text.holdChapters(ofBook: Fixture.bookID)
        let coordinator = harness.coordinator!
        #expect(coordinator.snapshot.book == nil)
        let first = result { () async throws(PlaybackError) in _ = try await coordinator.play(bookID: Fixture.bookID) }
        #expect(try await longSign(harness) == ChapterWait(bookID: Fixture.bookID, chapterIndex: 1, isLong: true))
        #expect(coordinator.snapshot.isPlayWaiting)
        #expect(coordinator.snapshot.book == nil)
        #expect(harness.text.heldChapterCalls == 1)

        // A second Play joins: one read, never ended and started over.
        let again = result { () async throws(PlaybackError) in _ = try await coordinator.play(bookID: Fixture.bookID) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(harness.text.heldChapterCalls == 1)
        #expect(harness.text.leftChapterUrgencies.isEmpty)
        #expect(coordinator.snapshot.isPlayWaiting)

        await coordinator.pause()
        #expect(await first.value == .gaveWay)
        #expect(await again.value == .gaveWay)
        await harness.settle()
        #expect(!coordinator.snapshot.isPlayWaiting)
        #expect(coordinator.snapshot.chapterWait == nil)
        #expect(coordinator.snapshot.lastError == nil)
        #expect(coordinator.snapshot.book == nil)
        #expect(coordinator.playsGiven == 0)
        #expect(coordinator.playsOfBooksGiven.isEmpty)
        #expect(harness.text.leftChapterUrgencies.count == 1)
        #expect(harness.text.heldChapterCalls == 0)
        await coordinator.positionsWritten()
        #expect(try await harness.positions.position(bookID: Fixture.bookID) == stored)

        // Once the chapter comes, the same command opens the book where it was and plays.
        harness.text.releaseChapters(ofBook: Fixture.bookID)
        try await coordinator.play(bookID: Fixture.bookID)
        await harness.settle()
        #expect(coordinator.lifecycle.phase == .playing)
        #expect(coordinator.playhead == harness.sentence(1, 0))
        #expect(coordinator.snapshot.hasListeningPosition)
        #expect(!coordinator.snapshot.isPlayWaiting)
    }

    /// A play that names another book than the play that waits joins nobody: it takes that
    /// play's place, as an open of its book does.
    @Test func aPlayOfAnotherBookTakesTheWaitingPlaysPlace() async throws {
        let harness = twoChapters(grace: .milliseconds(40))
        harness.text.add(
            bookID: "other", metadata: BookMetadata(title: "另一本", author: nil, language: "zh-CN"),
            chapters: [Fixture.chapter(0, paragraphs: [2])])
        try await pausedUnderARuleThatDoesNotEnd(harness)
        let coordinator = harness.coordinator!
        let first = result { () async throws(PlaybackError) in _ = try await coordinator.play() }
        #expect(try await longSign(harness) != nil)
        try await coordinator.play(bookID: "other")
        #expect(await first.value == .gaveWay)
        await harness.settle()
        #expect(coordinator.snapshot.book?.bookID == "other")
        #expect(coordinator.lifecycle.phase == .playing)
        #expect(coordinator.snapshot.lastError == nil)
        #expect(!coordinator.snapshot.isPlayWaiting)
        #expect(coordinator.playsGiven == 0)
        harness.text.releaseChapters(ofBook: Fixture.bookID)
    }

    /// A command about the same book that takes a waiting command's place goes on with its
    /// wait: the sign stays up between the two (a move while a Play waits), with no error.
    @Test func theSignStaysWhenALaterCommandAboutTheBookTakesOver() async throws {
        let harness = twoChapters(grace: .milliseconds(40))
        try await pausedUnderARuleThatDoesNotEnd(harness)
        let coordinator = harness.coordinator!
        let record = recording(harness)
        let playing = result { () async throws(PlaybackError) in _ = try await coordinator.play() }
        #expect(try await longSign(harness) != nil)
        let moving = result { () async throws(PlaybackError) in
            try await coordinator.seek(to: TextPosition(chapterIndex: 0, utf16Offset: 0))
        }
        #expect(await playing.value == .gaveWay)
        try await waitFor { harness.text.heldChapterCalls == 1 }
        try await Task.sleep(for: .milliseconds(100))
        harness.text.releaseChapters(ofBook: Fixture.bookID)
        #expect(await moving.value == nil)
        await harness.settle()
        #expect(harness.coordinator.snapshot.chapterWait == nil)
        try await Task.sleep(for: .milliseconds(50))
        record.cancel()
        let seen = await record.value
        #expect(seen.allSatisfy { $0.error == nil }, "\(seen)")
        // Once the sign is up it stays until the move is done: its last snapshot.
        let fromTheSign = Array(seen.drop { !$0.waits })
        #expect(fromTheSign.dropLast().allSatisfy { $0.waits }, "\(seen)")
    }

    // MARK: - The reader's rest does not end a play (owner: no time limit for what a listener asked for)

    /// The reader shows the book and comes to rest while a Play waits for its chapter. The
    /// rest only puts the book where its next play starts: the Play goes on waiting, and
    /// plays when the chapter comes. The rest does not wait with it: the play has no time
    /// limit, and the reader's button that opens the player awaits the rest
    /// (`AppModel.openForReader`), so it returns after the read's grace with nothing placed.
    /// Before, it queued behind the play for as long as the wait lasted.
    @Test func theReadersRestDoesNotEndAPlayThatWaitsNorWaitWithIt() async throws {
        let harness = twoChapters()
        try await pausedUnderARuleThatDoesNotEnd(harness)
        let coordinator = harness.coordinator!
        coordinator.setReaderBook(Fixture.bookID)
        let playing = result { () async throws(PlaybackError) in _ = try await coordinator.play() }
        #expect(try await longSign(harness) != nil)
        let rested = Flag()
        let resting = Task {
            await coordinator.placeAtReadingPlace()
            rested.isSet = true
        }
        try await waitFor { rested.isSet }
        #expect(rested.isSet, "the rest waits behind the play")
        // The play still waits, for the same read.
        #expect(harness.text.heldChapterCalls == 1)
        #expect(harness.text.leftChapterUrgencies.isEmpty)
        #expect(harness.coordinator.snapshot.chapterWait != nil)
        #expect(harness.coordinator.snapshot.lastError == nil)
        harness.text.releaseChapters(ofBook: Fixture.bookID)
        #expect(await playing.value == nil)
        await resting.value
        await harness.settle()
        #expect(harness.coordinator.lifecycle.phase == .playing)
        #expect(harness.coordinator.snapshot.lastError == nil)
    }

    // MARK: - A question does not end a play, nor wait with it (Siri's Where Am I)

    /// Where Am I and Get Current Sentence while a Play waits for its chapter: they are
    /// answered with the place that is known, within the read's grace, and the Play goes on
    /// waiting. Before, the placement they make first queued behind the play (Siri gave up
    /// after its five seconds), and the answer itself ended the play with an error.
    @Test func aQuestionIsAnsweredWhileAPlayWaits() async throws {
        let harness = twoChapters()
        try await pausedUnderARuleThatDoesNotEnd(harness)
        let coordinator = harness.coordinator!
        let text = try #require(harness.coordinator.snapshot.sentenceText)
        let chapter = harness.coordinator.playhead.chapterIndex
        let record = recording(harness)
        let playing = result { () async throws(PlaybackError) in _ = try await coordinator.play() }
        #expect(try await longSign(harness) != nil)
        let answered = Flag()
        let asking = Task { () -> (String?, ListeningProgress?) in
            // As `NovelHereServices.currentSentenceText` and `readingStatus` ask.
            await coordinator.placeAtReadingPlace()
            let sentence = await coordinator.currentSentenceText()
            await coordinator.placeAtReadingPlace()
            let progress = await coordinator.listeningProgress()
            answered.isSet = true
            return (sentence, progress)
        }
        try await waitFor { answered.isSet }
        #expect(answered.isSet, "the question waits behind the play")
        // The play still waits, for the same read, and nothing failed.
        #expect(harness.text.heldChapterCalls == 1)
        #expect(harness.text.leftChapterUrgencies.isEmpty)
        #expect(harness.coordinator.snapshot.chapterWait != nil)
        harness.text.releaseChapters(ofBook: Fixture.bookID)
        let (sentence, progress) = await asking.value
        #expect(sentence == text)
        #expect(progress?.bookID == Fixture.bookID)
        #expect(progress?.chapterIndex == chapter)
        #expect(await playing.value == nil)
        await harness.settle()
        #expect(harness.coordinator.lifecycle.phase == .playing)
        try await Task.sleep(for: .milliseconds(50))
        record.cancel()
        let seen = await record.value
        #expect(seen.allSatisfy { $0.error == nil }, "\(seen)")
    }

    /// The same while listening: a rule that does not end was saved, and its re-read holds
    /// the gate while the queued audio plays on. The question is answered, and the read
    /// (which the listener waits to hear the rest from) is not ended for it.
    @Test func aQuestionIsAnsweredWhileARuleIsAppliedBehindTheAudio() async throws {
        let harness = twoChapters()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay(at: .bookStart)
        await harness.play(item: 0, atSeconds: 1)
        await harness.settle()
        let text = try #require(harness.coordinator.snapshot.sentenceText)
        harness.text.holdChapters(ofBook: Fixture.bookID)
        let coordinator = harness.coordinator!
        let changed = Task { await coordinator.handleTextChange(.rulesChanged(bookID: Fixture.bookID)) }
        try await waitFor { harness.text.heldChapterCalls == 1 }
        let answered = Flag()
        let asking = Task { () -> String? in
            await coordinator.placeAtReadingPlace()
            let sentence = await coordinator.currentSentenceText()
            _ = await coordinator.listeningProgress()
            answered.isSet = true
            return sentence
        }
        try await waitFor { answered.isSet }
        #expect(answered.isSet, "the question waits behind the read")
        #expect(harness.text.heldChapterCalls == 1)
        #expect(harness.text.leftChapterUrgencies.isEmpty)
        #expect(harness.coordinator.lifecycle.phase == .playing)
        #expect(harness.coordinator.snapshot.lastError == nil)
        harness.text.releaseChapters(ofBook: Fixture.bookID)
        #expect(await asking.value == text)
        await changed.value
        await harness.settle()
        #expect(harness.coordinator.lifecycle.phase == .playing)
        #expect(harness.coordinator.snapshot.lastError == nil)
    }

    // MARK: - The players follow the playhead after a rule saved while listening (finding 2)

    enum Ending: CaseIterable {
        case pause, stop, remotePause
    }

    /// The release session's case: a pronunciation rule that does not end is saved while
    /// listening. The audio queued plays on behind the re-read; the listener pauses (or
    /// stops), and the pause's own reading of the position moves the playhead to the
    /// sentence the audio is in, in the chapter that is no longer held. The players show
    /// that sentence, its text, the time and the chapter's length, and the place is written.
    /// Before: no sentence, no text, 0:00 and no length, and nothing written.
    @Test(arguments: Ending.allCases)
    func thePlayersFollowThePlayheadAfterARuleSavedWhileListening(_ ending: Ending) async throws {
        let harness = twoChapters()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay(at: .bookStart)
        await harness.play(item: 0, atSeconds: 1)
        await harness.settle()
        let before = harness.coordinator.snapshot
        #expect(before.sentence?.sentenceIndex == 0)
        let length = try #require(before.chapterDurationSeconds)

        harness.text.holdChapters(ofBook: Fixture.bookID)
        let coordinator = harness.coordinator!
        let changed = Task { await coordinator.handleTextChange(.rulesChanged(bookID: Fixture.bookID)) }
        try await waitFor { harness.text.heldChapterCalls == 1 }
        try await Task.sleep(for: .milliseconds(100))
        // The audio plays on behind the read: the renderer is 9 s into the item now.
        let item = try #require(harness.queue.first)
        harness.renderer.setPosition(
            RenderPosition(item: item.id, sample: CanonicalAudio.sampleCount(forSeconds: harness.startSeconds(of: item) + 9)))
        switch ending {
        case .pause: await coordinator.pause()
        case .stop: await coordinator.stop()
        case .remotePause: await coordinator.handle(.remoteCommand(.pause))
        }
        await changed.value
        await harness.settle()

        let after = harness.coordinator.snapshot
        let playhead = harness.coordinator.playhead
        #expect(after.state == .paused)
        #expect(harness.coordinator.book?.chapters[0] == nil)
        // The audio moved on, and so did the playhead.
        #expect(playhead.chapterIndex == 0)
        #expect(playhead.sentenceIndex > 0)
        // What is shown is that sentence, with the times of that place.
        #expect(after.sentence?.chapterIndex == 0)
        #expect(after.sentence?.sentenceIndex == playhead.sentenceIndex)
        #expect(after.sentenceText?.isEmpty == false)
        #expect(after.sentenceText != before.sentenceText)
        #expect(after.chapterElapsedSeconds > before.chapterElapsedSeconds)
        #expect(after.chapterDurationSeconds == length)
        #expect(after.lastError == nil)
        // And it is written as the listening position.
        await harness.coordinator.positionsWritten()
        let stored = try #require(harness.coordinator.storedPosition(at: playhead))
        let written = try await harness.positions.position(bookID: Fixture.bookID)
        #expect(written == stored)

        // The chapter comes: the same sentence, read from the chapter itself.
        harness.text.releaseChapters(ofBook: Fixture.bookID)
        _ = try await coordinator.play()
        await harness.settle()
        #expect(harness.coordinator.book?.chapters[0] != nil)
        #expect(harness.coordinator.book?.shownOnly[0] == nil)
        #expect(harness.coordinator.snapshot.sentenceText == after.sentenceText)
    }

    // MARK: - A slow chapter does not stop the place from following the reader (finding 3)

    /// The release session's case: a rule that is slow but ends. The reader rests in a
    /// chapter that is not held, and rests again before it has come: the first read gives
    /// way. The book is not counted as held up for that, so once the chapter can come, the
    /// next rest puts the book there. Before, the player over the reader and Where Am I
    /// never followed the reader again until a Play or a change of the rules.
    @Test func aSlowChapterDoesNotStopThePlaceFromFollowingTheReader() async throws {
        let harness = twoChapters()
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        await harness.settle()
        harness.coordinator.setReaderBook(Fixture.bookID)
        harness.coordinator.setReadingPlace(TextPosition(chapterIndex: 1, utf16Offset: 0), bookID: Fixture.bookID)
        harness.text.holdChapters(ofBook: Fixture.bookID)
        let coordinator = harness.coordinator!
        let first = Task { await coordinator.placeAtReadingPlace() }
        try await waitFor { harness.text.heldChapterCalls == 1 }
        // The second rest, while the first one's chapter is still being made.
        let second = Task { await coordinator.placeAtReadingPlace() }
        await first.value
        #expect(harness.text.leftChapterUrgencies.count == 1)
        #expect(harness.coordinator.booksHeldUp.isEmpty)
        // The slow rule has finished: the second rest's read of the chapter comes.
        try await waitFor { harness.text.heldChapterCalls == 1 }
        harness.text.releaseChapters(ofBook: Fixture.bookID)
        await second.value
        await harness.settle()
        #expect(harness.coordinator.playhead.chapterIndex == 1)
        #expect(harness.coordinator.booksHeldUp.isEmpty)
    }

    /// The reader closes during such a read: the read ends with it (nobody waits), and the
    /// book is not counted as held up, so the reader that opens it next is followed.
    @Test func theReaderClosingDuringItsReadDoesNotHoldTheBookUp() async throws {
        let harness = twoChapters(grace: .seconds(600))
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        await harness.settle()
        harness.coordinator.setReaderBook(Fixture.bookID)
        harness.coordinator.setReadingPlace(TextPosition(chapterIndex: 1, utf16Offset: 0), bookID: Fixture.bookID)
        harness.text.holdChapters(ofBook: Fixture.bookID)
        let coordinator = harness.coordinator!
        let placing = Task { await coordinator.placeAtReadingPlace() }
        try await waitFor { harness.text.heldChapterCalls == 1 }
        coordinator.setReaderBook(nil)
        await placing.value
        // Nothing of playback reads with no reader and nobody listening.
        #expect(harness.text.heldChapterCalls == 0)
        #expect(harness.coordinator.readUnderWay == nil)
        #expect(harness.coordinator.booksHeldUp.isEmpty)

        harness.text.releaseChapters(ofBook: Fixture.bookID)
        coordinator.setReaderBook(Fixture.bookID)
        await coordinator.placeAtReadingPlace()
        #expect(harness.coordinator.playhead.chapterIndex == 1)
    }

    // MARK: - Siri's questions with no reader (finding 6)

    /// Where Am I and Get Current Sentence put the open book where its next play starts
    /// before they read (`placeAtReadingPlace`). With no reader on the book nobody waits
    /// for that place: its chapter is waited for only for the grace, the question is
    /// answered from the place that is known, and nothing goes on reading. Before, the read
    /// had no limit and held the gate until some command came.
    @Test func aPlacementWithNoReaderEndsAfterItsGrace() async throws {
        let harness = twoChapters()
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        await harness.settle()
        let text = harness.coordinator.snapshot.sentenceText
        #expect(text?.isEmpty == false)
        harness.coordinator.setReadingPlace(TextPosition(chapterIndex: 1, utf16Offset: 0), bookID: Fixture.bookID)
        harness.text.holdChapters(ofBook: Fixture.bookID)
        let coordinator = harness.coordinator!

        let done = Task { () -> String? in
            await coordinator.placeAtReadingPlace()
            return await coordinator.currentSentenceText()
        }
        let answer = await done.value
        #expect(answer == text)
        #expect(harness.text.heldChapterCalls == 0)
        #expect(harness.text.leftChapterUrgencies.count == 1)
        #expect(harness.coordinator.gate.isIdle)
        #expect(harness.coordinator.readUnderWay == nil)
        #expect(harness.coordinator.playhead.chapterIndex == 0)
        // Not known not to come: the next question, or the reader's rest, reads it again.
        #expect(harness.coordinator.booksHeldUp.isEmpty)

        harness.text.releaseChapters(ofBook: Fixture.bookID)
        await coordinator.placeAtReadingPlace()
        #expect(harness.coordinator.playhead.chapterIndex == 1)
    }
}
