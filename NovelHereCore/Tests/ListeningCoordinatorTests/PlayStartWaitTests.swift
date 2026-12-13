import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSControl
import TTSPlanning
@testable import ListeningCoordinator

/// Decision 84: two waits for the cloud voice, and none when it can't be reached. Owner:
/// "if the buffer was empty and it's not currently playing, when the user demands playing,
/// we should prioritize cloud voice even if we need to wait for seconds", then "let's make
/// them 2 separate settings in the settings, default to 10s and 4s. and timeout immediately
/// if internet (or the local TTS server) is not reachable", then, on seeks and taps: "all of
/// them should count as At Play because they are directly from user actions. we only do the
/// 4s when it's naturally playing."
///
/// - A wait that begins with a command of the listener (a Play, a move of the playhead:
///   a seek, Play from Here, a step, a chapter jump, Previous / Next; a change of speed or
///   voice) waits When You Play or Jump (`playStartGrace`, 10 s) until that command's first
///   audio is heard; a wait while playing on (the buffer running out, a resume at an
///   interruption's end) is When the Buffer Runs Out's (`localVoiceGrace`, 4 s).
/// - While the cloud can't play (`CloudPlayability.cloudCanPlay` false), whichever wait
///   applies ends at once in the on-device voice, unless it is "never".
@MainActor @Suite struct PlayStartWaitTests {
    /// Opens and plays with nothing stored: the play's wait from 100.
    static func playIntoNothing(
        preferences: ListeningPreferences = ListeningPreferences(), link: LinkStatus = Fixture.healthy
    ) async throws -> (Harness, PlayStart) {
        let harness = Harness(preferences: preferences)
        await harness.start(link: link)
        let start = try await harness.openAndPlay()
        return (harness, start)
    }

    /// Plays stored sentences 0-1 of chapter 0 (paragraphs of 3 and 3; the rest, and chapter
    /// 1's 3 sentences, have no audio) from 100, with the clock at 101.
    static func playingStored() async throws -> Harness {
        // Next steps 3 sentences, past the stored audio, as the sentence step does.
        let harness = Harness(
            chapters: [Fixture.chapter(0, paragraphs: [3, 3]), Fixture.chapter(1, paragraphs: [3])],
            preferences: ListeningPreferences(steps: StepSettings(skip: SkipStep(amount: 3, unit: .sentence))))
        await harness.store(chapter: 0, [0..<2])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.advance(to: 101)
        return harness
    }

    /// Play from Here on sentence `index` of chapter 0 (a tap, the reader's held sentence).
    static func playFromHere(_ harness: Harness, sentence index: Int) async throws {
        let chapter = await harness.chapter(0)
        try await harness.coordinator.seek(
            to: TextPosition(chapterIndex: 0, utf16Offset: chapter.sentences[index].sentence.range.lowerBound))
        await harness.settle()
    }

    /// Links on which the cloud can't play (`CloudPlayability.cloudCanPlay` false) while
    /// cloud audio is still expected: no path, a satellite-only path, the server in trouble,
    /// a rate limit longer than what is stored ahead. (A failed check is one too, but a Play
    /// has the link checked again: `aCheckThatFailedBeforeAPlayDoesNotEndItsWait`.)
    nonisolated static let unreachable: [LinkStatus] = [
        Fixture.offline,
        LinkStatus(activeConfigID: Fixture.configID, activeVoice: Fixture.voice, state: .healthy, outlook: .expected, path: .satelliteOnly),
        LinkStatus(activeConfigID: Fixture.configID, activeVoice: Fixture.voice, state: .serverTrouble, outlook: .expected),
        LinkStatus(
            activeConfigID: Fixture.configID, activeVoice: Fixture.voice, state: .rateLimited,
            configs: [ConfigLinkStatus(configID: Fixture.configID, state: .rateLimited, retryInSeconds: 90)], outlook: .expected,
            rateLimitOutlastsBuffer: true),
    ]

    // MARK: - The play's wait

    @Test func aPlayWithNothingStoredWaitsTenSecondsForTheCloudVoice() async throws {
        let (harness, start) = try await Self.playIntoNothing()
        #expect(start == .waitingForCloud)
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
        #expect(harness.scheduler.lastDemand?.activity == .waitingForNetwork(since: 100))
        #expect(harness.coordinator.graceDeadline == 110)
        await harness.advance(to: 104)
        #expect(harness.voices.renders.isEmpty)
        await harness.advance(to: 109.9)
        #expect(harness.voices.renders.isEmpty)
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
        await harness.advance(to: 110)
        let chapter = await harness.chapter(0)
        #expect(harness.voices.renders.first?.text == chapter.sentences[0].ttsText)
        #expect(harness.queue.first?.isLocal == true)
        #expect(harness.coordinator.snapshot.state == .onDeviceVoice)
    }

    @Test func cloudAudioThatArrivesWithinTheWaitPlaysAndTheOnDeviceVoiceNever() async throws {
        let (harness, _) = try await Self.playIntoNothing()
        await harness.advance(to: 107)
        #expect(harness.voices.renders.isEmpty)
        let records = await harness.store(chapter: 0, [0..<2], publish: true)
        #expect(harness.queue.first?.cloudRun?.pieceID == records[0].id)
        await harness.play(item: 0)
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.coordinator.graceDeadline == nil)
        await harness.advance(to: 111)
        #expect(harness.voices.renders.isEmpty)
        #expect(!harness.queue.contains { $0.isLocal })
    }

    /// When You Play or Jump decides the play's wait whatever When the Buffer Runs Out says.
    @Test(arguments: [
        (LocalVoiceGrace.immediately, LocalVoiceGrace.minutes3),
        (.seconds4, .never),
        (.seconds30, .immediately),
        (.never, .immediately),
    ])
    func thePlaysWaitIsItsOwnSetting(playStart: LocalVoiceGrace, buffer: LocalVoiceGrace) async throws {
        let (harness, start) = try await Self.playIntoNothing(
            preferences: ListeningPreferences(localVoiceGrace: buffer, playStartGrace: playStart))
        guard let seconds = playStart.seconds else {
            #expect(start == .waitingForCloud)
            await harness.advance(to: 1_000)
            #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
            #expect(harness.voices.renders.isEmpty)
            return
        }
        if seconds == 0 {
            #expect(start == .onDeviceVoice)
            #expect(harness.queue.first?.isLocal == true)
            return
        }
        #expect(start == .waitingForCloud)
        #expect(harness.coordinator.graceDeadline == 100 + seconds)
        await harness.advance(to: 100 + seconds - 0.1)
        #expect(harness.voices.renders.isEmpty, "\(playStart) with \(buffer)")
        await harness.advance(to: 100 + seconds)
        #expect(harness.queue.first?.isLocal == true, "\(playStart) with \(buffer)")
    }

    /// Once the play's first audio is heard, a wait is the buffer's: a stall mid-listening
    /// hands off after 4 s, not 10; and the buffer's 30 s leaves the play's 10 s alone.
    @Test func afterThePlaysFirstAudioAWaitIsTheBuffers() async throws {
        let (harness, _) = try await Self.playIntoNothing()
        await harness.advance(to: 103)
        await harness.store(chapter: 0, [0..<2], publish: true)
        await harness.play(item: 0)
        await harness.advance(to: 105)
        await harness.deliver(.finished(try #require(harness.queue.first).id))
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
        #expect(harness.coordinator.graceDeadline == 109)
        await harness.advance(to: 108.9)
        #expect(harness.voices.renders.isEmpty)
        await harness.advance(to: 109)
        #expect(harness.queue.first?.isLocal == true)

        let long = try await Self.playIntoNothing(preferences: ListeningPreferences(localVoiceGrace: .seconds30)).0
        #expect(long.coordinator.graceDeadline == 110)
        await long.advance(to: 109.9)
        #expect(long.voices.renders.isEmpty)
        await long.advance(to: 110)
        #expect(long.queue.first?.isLocal == true)
    }

    /// The on-device voice heard after the play's wait is its first audio too: a later wait
    /// is the buffer's.
    @Test func theOnDeviceVoiceIsThePlaysFirstAudioToo() async throws {
        let (harness, _) = try await Self.playIntoNothing(
            preferences: ListeningPreferences(localVoiceGrace: .seconds30, playStartGrace: .immediately))
        #expect(harness.queue.first?.isLocal == true)
        await harness.play(item: 0)
        #expect(!harness.coordinator.commandAwaitsFirstAudio)
    }

    @Test func aPauseDuringThePlaysWaitThenPlayStartsANewWait() async throws {
        let (harness, _) = try await Self.playIntoNothing()
        await harness.advance(to: 106)
        await harness.coordinator.pause()
        await harness.settle()
        #expect(harness.coordinator.snapshot.state == .paused)
        await harness.advance(to: 108)
        #expect(try await harness.coordinator.play() == .waitingForCloud)
        await harness.settle()
        #expect(harness.coordinator.graceDeadline == 118)
        await harness.advance(to: 117.9)
        #expect(harness.voices.renders.isEmpty)
        await harness.advance(to: 118)
        #expect(harness.queue.first?.isLocal == true)
    }

    /// A Play while paused inside an item resumes audio at once: that is the play's first
    /// audio, so the next wait is the buffer's.
    @Test func aPlayThatResumesAnItemHearsItsAudioAtOnce() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<2])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.advance(to: 101)
        await harness.coordinator.pause()
        await harness.settle()
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(!harness.coordinator.commandAwaitsFirstAudio)
        await harness.advance(to: 102)
        await harness.deliver(.finished(try #require(harness.queue.first).id))
        #expect(harness.coordinator.graceDeadline == 106)
    }

    // MARK: - Every command of the listener waits as a Play does

    /// What the listener does while playing stored sentences 0-1 (`playingStored`): every
    /// one lands in text with no audio.
    enum Command: String, CaseIterable, Sendable {
        /// A seek by time (the buttons' steps, Siri, the progress slider).
        case seek
        /// Three sentences on.
        case sentenceStep
        /// A tap, or "play from here" on a held sentence.
        case playFromHere
        /// The next chapter (Next Chapter, the contents).
        case chapterJump
        /// Next from the lock screen, CarPlay or headphones.
        case remoteNext

        func perform(on harness: Harness) async throws {
            switch self {
            case .seek:
                try await harness.coordinator.seek(SeekRequest(amount: 10, unit: .second, direction: .forward))
            case .sentenceStep:
                try await harness.coordinator.seek(SeekRequest(amount: 3, unit: .sentence, direction: .forward))
            case .playFromHere:
                try await PlayStartWaitTests.playFromHere(harness, sentence: 4)
            case .chapterJump:
                try await harness.coordinator.seek(SeekRequest(amount: 1, unit: .chapter, direction: .forward))
            case .remoteNext:
                await harness.coordinator.handle(.remoteCommand(.nextTrack))
            }
            await harness.settle()
        }
    }

    /// A move of the playhead while playing, into text with no audio: the wait of When You
    /// Play or Move (10 s) from the move, not the buffer's 4 s.
    @Test(arguments: Command.allCases)
    func everyMoveWhilePlayingWaitsAsAPlayDoes(command: Command) async throws {
        let harness = try await Self.playingStored()
        try await command.perform(on: harness)
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork, "\(command)")
        #expect(harness.coordinator.graceDeadline == 111, "\(command)")
        await harness.advance(to: 110.9)
        #expect(harness.voices.renders.isEmpty, "\(command)")
        await harness.advance(to: 111)
        #expect(harness.queue.first?.isLocal == true, "\(command)")
    }

    /// After a move's first audio, a stall waits the buffer's 4 s: the move's wait ends
    /// with its first audio.
    @Test func afterAMovesFirstAudioAStallWaitsTheBuffers() async throws {
        let harness = try await Self.playingStored()
        try await Self.playFromHere(harness, sentence: 4)
        await harness.advance(to: 105)
        let records = await harness.store(chapter: 0, [0..<2, 4..<5], publish: true)
        #expect(harness.queue.first?.cloudRun?.pieceID == records[1].id)
        await harness.play(item: 0)
        await harness.advance(to: 106)
        await harness.deliver(.finished(try #require(harness.queue.first).id))
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
        #expect(harness.coordinator.graceDeadline == 110)
        await harness.advance(to: 110)
        #expect(harness.queue.first?.isLocal == true)
    }

    /// A speed change restarts the sentence at the new speed: with nothing stored at it, the
    /// wait of When You Play or Jump; after its first audio, a stall waits the buffer's.
    @Test func aSpeedChangeWaitsAsAPlayDoes() async throws {
        let (harness, _) = try await SpeedRestartTests.playing()
        await harness.advance(to: 101)
        await SpeedRestartTests.fastAudio(harness)
        await harness.coordinator.setRate(1.5)
        await harness.settle()
        #expect(harness.restarts == 1)
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
        #expect(harness.coordinator.graceDeadline == 111)
        await harness.advance(to: 110)
        #expect(harness.queue.isEmpty)
        #expect(harness.voices.renders.isEmpty)
        let chapter = await harness.chapter(0)
        let fast = Fixture.piece(chapter, sentences: 0..<1, fingerprint: Fixture.fastVoice)
        harness.pieces.add(fast)
        await harness.publish(Fixture.audio(chapter, stored: [fast], revision: 3, fingerprint: Fixture.fastVoice, listsVoice: true))
        #expect(harness.queue.first?.cloudRun?.pieceID == fast.id)
        await harness.play(item: 0)
        await harness.deliver(.finished(try #require(harness.queue.first).id))
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
        #expect(harness.coordinator.graceDeadline == 114)
    }

    /// A command during a wait starts a wait of its own, from the command: a seek 3 s into
    /// the buffer's wait, or 2 s into a Play's, waits 10 s from the seek.
    @Test func aCommandDuringAWaitWaitsFromTheCommand() async throws {
        let stalled = try await HandOffTests.runOut()
        #expect(stalled.coordinator.graceDeadline == 104)
        await stalled.advance(to: 103)
        try await Self.playFromHere(stalled, sentence: 4)
        #expect(stalled.scheduler.lastDemand?.activity == .waitingForNetwork(since: 103))
        #expect(stalled.coordinator.graceDeadline == 113)
        await stalled.advance(to: 112.9)
        #expect(stalled.voices.renders.isEmpty)

        let (waiting, _) = try await Self.playIntoNothing()
        await waiting.advance(to: 102)
        try await Self.playFromHere(waiting, sentence: 4)
        #expect(waiting.coordinator.graceDeadline == 112)
    }

    /// After the on-device voice took over, a Play with nothing left to resume, or a move,
    /// gives the cloud voice its wait again: the listener asked to hear the book now.
    @Test func aCommandAfterTheOnDeviceVoiceTookOverWaitsForTheCloudAgain() async throws {
        let harness = try await HandOffTests.runOut()
        await harness.advance(to: 104)
        #expect(harness.queue.first?.isLocal == true)
        await harness.play(item: 0)
        await harness.advance(to: 105)
        await harness.coordinator.pause()
        await harness.settle()
        // The keep-ready window ends: what was queued is let go.
        await harness.advance(to: 200)
        #expect(harness.queue.isEmpty)
        let renders = harness.voices.renders.count
        #expect(try await harness.coordinator.play() == .waitingForCloud)
        await harness.settle()
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
        #expect(harness.coordinator.graceDeadline == 210)
        await harness.advance(to: 209.9)
        #expect(harness.voices.renders.count == renders)
        await harness.advance(to: 210)
        #expect(harness.queue.first?.isLocal == true)

        let reading = try await HandOffTests.runOut()
        await reading.advance(to: 104)
        await reading.play(item: 0)
        await reading.advance(to: 105)
        try await Self.playFromHere(reading, sentence: 4)
        #expect(reading.coordinator.snapshot.state == .waitingForNetwork)
        #expect(reading.coordinator.graceDeadline == 115)
    }

    // MARK: - A wait while playing on is the buffer's

    /// A resume at an interruption's end is not the listener's command: after playing on,
    /// its wait is the buffer's, from the resume.
    @Test func aResumeAtAnInterruptionsEndWaitsTheBuffers() async throws {
        let harness = try await HandOffTests.runOut()
        await harness.advance(to: 102)
        await harness.coordinator.handle(.interruptionBegan())
        await harness.settle()
        await harness.advance(to: 105)
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        await harness.settle()
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
        #expect(harness.coordinator.graceDeadline == 109)
        await harness.advance(to: 109)
        #expect(harness.queue.first?.isLocal == true)
    }

    /// A command whose first audio has not been heard keeps its wait through an
    /// interruption: a seek made during it, and a Play's wait it cut short.
    @Test func anInterruptionKeepsTheWaitOfACommandNotHeardYet() async throws {
        let harness = try await Self.playingStored()
        await harness.coordinator.handle(.interruptionBegan())
        await harness.settle()
        await harness.advance(to: 102)
        try await Self.playFromHere(harness, sentence: 4)
        await harness.advance(to: 105)
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        await harness.settle()
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
        #expect(harness.coordinator.graceDeadline == 115)

        let (waiting, _) = try await Self.playIntoNothing()
        await waiting.advance(to: 102)
        await waiting.coordinator.handle(.interruptionBegan())
        await waiting.settle()
        await waiting.advance(to: 105)
        await waiting.coordinator.handle(.interruptionEnded(shouldResume: true))
        await waiting.settle()
        #expect(waiting.coordinator.graceDeadline == 115)
    }

    // MARK: - No wait when the cloud can't be reached

    @Test(arguments: Self.unreachable)
    func whenTheCloudCannotPlayAPlayReadsWithTheOnDeviceVoiceAtOnce(link: LinkStatus) async throws {
        let (harness, start) = try await Self.playIntoNothing(link: link)
        #expect(start == .onDeviceVoice)
        #expect(harness.clock.now() == 100)
        let chapter = await harness.chapter(0)
        #expect(harness.voices.renders.first?.text == chapter.sentences[0].ttsText)
        #expect(harness.queue.first?.isLocal == true)
        #expect(harness.coordinator.graceDeadline == nil)
    }

    /// "Never Use On-Device Voice" stays never: with no path the play waits for the cloud.
    @Test func withNeverAPlayWithNoPathWaits() async throws {
        let (harness, start) = try await Self.playIntoNothing(
            preferences: ListeningPreferences(playStartGrace: .never), link: Fixture.offline)
        #expect(start == .waitingForCloud)
        await harness.advance(to: 1_000)
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
        #expect(harness.voices.renders.isEmpty)
        // The path comes back and the audio with it: the cloud voice.
        await harness.setLink(Fixture.healthy)
        let records = await harness.store(chapter: 0, [0..<2], publish: true)
        #expect(harness.queue.first?.cloudRun?.pieceID == records[0].id)
    }

    /// A Play has the link checked again (the scheduler re-creates its path monitor, and
    /// every host owes a check), so a check that failed before it does not end the Play's
    /// wait: with the link back, the cloud voice reads first. The Play's own check failing
    /// ends it at once.
    @Test func aCheckThatFailedBeforeAPlayDoesNotEndItsWait() async throws {
        let failed = PlayFirstPlaybackTests.link(.degraded, failedCheck: true)
        let (harness, start) = try await Self.playIntoNothing(link: failed)
        #expect(start == .waitingForCloud)
        #expect(harness.coordinator.graceDeadline == 110)
        await harness.advance(to: 100.75)
        let records = await harness.store(chapter: 0, [0..<2], publish: true)
        #expect(harness.queue.first?.cloudRun?.pieceID == records[0].id)
        #expect(harness.voices.renders.isEmpty)

        let (dead, _) = try await Self.playIntoNothing(link: failed)
        await dead.advance(to: 100.5)
        await dead.setLink(failed)
        #expect(dead.clock.now() == 100.5)
        #expect(dead.queue.first?.isLocal == true)
    }

    /// A play right after launch, before any check (no state, the path unproven): the cloud
    /// can play, so the play waits; `degraded` with no failed check still waits; a check
    /// that then fails ends the wait at once.
    @Test func aCheckThatFailsDuringThePlaysWaitEndsItAtOnce() async throws {
        let unchecked = LinkStatus(activeConfigID: Fixture.configID, activeVoice: Fixture.voice, outlook: .expected)
        let (harness, start) = try await Self.playIntoNothing(link: unchecked)
        #expect(start == .waitingForCloud)
        #expect(harness.coordinator.graceDeadline == 110)
        await harness.advance(to: 102)
        await harness.setLink(PlayFirstPlaybackTests.link(.degraded))
        await harness.advance(to: 103)
        #expect(harness.voices.renders.isEmpty)
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
        await harness.setLink(PlayFirstPlaybackTests.link(.degraded, failedCheck: true))
        #expect(harness.clock.now() == 103)
        #expect(harness.queue.first?.isLocal == true)

        // The path goes away during the wait: at once too.
        let (offline, _) = try await Self.playIntoNothing()
        await offline.advance(to: 105)
        await offline.setLink(Fixture.offline)
        #expect(offline.queue.first?.isLocal == true)
    }

    /// A server that never answers fails its check only at the check's 11 s limit
    /// (`ProbeRequest.deadlineSeconds`). The play's 10 s wait does not wait for that check:
    /// it ends on time in the on-device voice (owner, 2026-12-08: "it should still fallback
    /// to on-device voice if the timeout was reached"), and the check failing a second
    /// later changes nothing.
    @Test func aCheckStillRunningDoesNotKeepThePlaysWaitFromEndingOnTime() async throws {
        let checking = PlayFirstPlaybackTests.link(.degraded)
        let (harness, start) = try await Self.playIntoNothing(link: checking)
        #expect(start == .waitingForCloud)
        #expect(harness.coordinator.graceDeadline == 110)
        await harness.advance(to: 109.9)
        #expect(harness.voices.renders.isEmpty)
        await harness.advance(to: 110)
        #expect(harness.queue.first?.isLocal == true)
        await harness.advance(to: 111)
        await harness.setLink(PlayFirstPlaybackTests.link(.degraded, failedCheck: true))
        #expect(harness.coordinator.snapshot.state == .onDeviceVoice)
    }

    /// Paused at a sentence with no audio, with no network (a tunnel, a flight); the app is
    /// suspended. The lock screen's Play after it does not trust the "no network" from
    /// before the suspension: it waits for the status of the new path monitor (about 0.6 s).
    /// With the network back the cloud voice reads; with truly no path the on-device voice
    /// reads at once.
    @Test(arguments: [false, true])
    func aPlayAfterASuspensionWaitsForAFreshPathReport(networkIsBack: Bool) async throws {
        let harness = try await Self.playingStored()
        try await Self.playFromHere(harness, sentence: 4)
        await harness.coordinator.pause()
        await harness.setLink(Fixture.offline)
        await harness.coordinator.handle(.enteredBackground)
        await harness.advance(to: 3_600)
        harness.scheduler.clear()
        await harness.coordinator.handle(.remoteCommand(.play))
        await harness.settle()
        #expect(harness.scheduler.triggers.first == .resumedFromSuspension)
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
        #expect(harness.voices.renders.isEmpty)
        await harness.advance(by: 0.6)
        if networkIsBack {
            await harness.setLink(Fixture.healthy)
            #expect(harness.voices.renders.isEmpty)
            #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
        } else {
            await harness.setLink(Fixture.offline)
            #expect(harness.queue.first?.isLocal == true)
        }
    }

    /// The same mid-listening: a dead link (a failed check while waiting) ends the buffer's
    /// wait at once; with no path the buffer running out goes to the on-device voice with no
    /// wait at all.
    @Test func midListeningACloudThatCannotPlayEndsTheWaitAtOnce() async throws {
        let waiting = try await HandOffTests.runOut()
        #expect(waiting.coordinator.graceDeadline == 104)
        await waiting.advance(to: 101)
        await waiting.setLink(PlayFirstPlaybackTests.link(.degraded, failedCheck: true))
        #expect(waiting.clock.now() == 101)
        #expect(waiting.queue.first?.isLocal == true)

        let harness = Harness()
        await harness.store(chapter: 0, [0..<2])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.setLink(Fixture.offline)
        // What is queued plays out; the on-device voice reads when it runs out, at once.
        #expect(harness.queue.map(\.isLocal) == [false])
        await harness.finishAndStartNext()
        #expect(harness.clock.now() == 100)
        #expect(harness.queue.first?.isLocal == true)
        #expect(harness.queue.first?.sentences == [harness.sentence(0, 2)])
        #expect(harness.coordinator.graceDeadline == nil)

        // Never stays never mid-listening too.
        let never = try await HandOffTests.runOut(preferences: ListeningPreferences(localVoiceGrace: .never))
        await never.setLink(Fixture.offline)
        await never.advance(to: 1_000)
        #expect(never.coordinator.snapshot.state == .waitingForNetwork)
        #expect(never.voices.renders.isEmpty)
    }

    /// Either wait changed during a wait applies at once.
    @Test func aChangeOfEitherWaitDuringAWaitAppliesAtOnce() async throws {
        let (harness, _) = try await Self.playIntoNothing()
        await harness.advance(to: 103)
        // The buffer's wait does not apply to a play's.
        await harness.coordinator.apply(ListeningPreferences(localVoiceGrace: .immediately))
        await harness.settle()
        #expect(harness.voices.renders.isEmpty)
        await harness.coordinator.apply(ListeningPreferences(localVoiceGrace: .immediately, playStartGrace: .seconds4))
        await harness.settle()
        #expect(harness.coordinator.graceDeadline == 104)
        await harness.coordinator.apply(ListeningPreferences(localVoiceGrace: .immediately, playStartGrace: .immediately))
        await harness.settle()
        #expect(harness.queue.first?.isLocal == true)
    }
}
