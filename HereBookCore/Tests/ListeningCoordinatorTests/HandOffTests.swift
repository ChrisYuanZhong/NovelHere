import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSControl
import TTSPlanning
@testable import ListeningCoordinator

/// PLAN 6.7 "When the buffer does run out" and the hand-off: waiting for the network, the
/// grace, the on-device voice (one sentence queued, gain-matched), and back to the cloud at
/// the first sentence it covers at an entry point.
@MainActor @Suite struct HandOffTests {
    /// Sentences 0-1 stored; the rest of the chapter is not there yet.
    static func runOut(preferences: ListeningPreferences = ListeningPreferences()) async throws -> Harness {
        let harness = Harness(preferences: preferences)
        await harness.store(chapter: 0, [0..<2])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.deliver(.finished(harness.queue[0].id))
        return harness
    }

    @Test func whenTheBufferRunsOutPlaybackWaitsForTheNetwork() async throws {
        let harness = try await Self.runOut()
        #expect(harness.queue.isEmpty)
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
        #expect(harness.scheduler.lastDemand?.activity == .waitingForNetwork(since: 100))
        #expect(harness.nowPlaying.infos.last?.state == .buffering)
        #expect(harness.playbackEvents.contains(.waitingForNetwork))
        // Not a pause: the renderer stays in play mode and nothing is held for a pause.
        #expect(harness.renderer.calls.last != .pause)
        #expect(harness.tasks.begun.isEmpty)
        // The first cloud audio resumes it by itself.
        let chapter = await harness.chapter(0)
        let more = Fixture.piece(chapter, sentences: 2..<6)
        harness.pieces.add(more)
        await harness.publish(Fixture.audio(chapter, stored: [Fixture.piece(chapter, sentences: 0..<2), more], revision: 2))
        #expect(harness.queue.first?.cloudRun?.pieceID == more.id)
        await harness.play(item: 0)
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.scheduler.lastDemand?.activity == .playing)
    }

    @Test func afterTheGraceTheOnDeviceVoiceSpeaks() async throws {
        let harness = try await Self.runOut()
        let chapter = await harness.chapter(0)
        #expect(harness.coordinator.graceDeadline == 104)
        await harness.advance(to: 103.9)
        #expect(harness.voices.renders.isEmpty)
        await harness.advance(to: 104)
        #expect(harness.voices.renders.first?.text == chapter.sentences[2].ttsText)
        #expect(harness.voices.renders.first?.voiceID == Fixture.localVoice.id)
        #expect(harness.queue.first?.isLocal == true)
        #expect(harness.coordinator.snapshot.state == .onDeviceVoice)
        guard case .localVoice(let playhead) = harness.scheduler.lastDemand?.activity else {
            Issue.record("the demand carries the on-device playhead")
            return
        }
        #expect(playhead.sentence == harness.sentence(0, 2))
        // The pace is measured on the render as it is heard: 2,400 samples (0.1 s) per
        // character at 1x, then the fixed gap after its "。".
        let characters = Double(chapter.sentences[2].ttsText.count)
        let pace = (0.1 * characters + JoinPolicy.localSentenceGapSeconds) / characters
        #expect(abs(playhead.secondsPerCharacter - pace) < 1e-6)
        #expect(abs(playhead.remainingSeconds - pace * characters) < 1e-6)
        await harness.play(item: 0)
        #expect(harness.nowPlaying.infos.last?.isOnDeviceVoice == true)
        #expect(harness.coordinator.snapshot.voice == .onDevice(voiceID: Fixture.localVoice.id, name: Fixture.localVoice.name))
        #expect(harness.playbackEvents.contains(.localVoiceStarted))
        #expect(harness.highlighted == harness.sentence(0, 2))
    }

    @Test func excludedSentencesAreSpokenByTheOnDeviceVoiceAtOnce() async throws {
        let harness = Harness()
        let chapter = await harness.chapter(0)
        harness.setAudio(Fixture.audio(chapter, localOnly: [0..<6]))
        await harness.start()
        #expect(try await harness.openAndPlay() == .onDeviceVoice)
        #expect(harness.clock.now() == 100)
        #expect(harness.voices.renders.map(\.text).prefix(1) == [chapter.sentences[0].ttsText])
        #expect(harness.queue.first?.isLocal == true)
    }

    @Test func withNothingToExpectFromTheCloudTheOnDeviceVoiceSpeaksAtOnce() async throws {
        let harness = Harness()
        await harness.start(link: LinkStatus(outlook: .unavailable(.noUsableConfig)))
        #expect(try await harness.openAndPlay() == .onDeviceVoice)
        #expect(harness.clock.now() == 100)
        #expect(harness.queue.first?.isLocal == true)

        // Waiting, and then the outlook turns: at once, without the rest of the grace.
        let waiting = try await Self.runOut()
        #expect(waiting.queue.isEmpty)
        await waiting.setLink(LinkStatus(outlook: .unavailable(.noUsableConfig)))
        #expect(waiting.clock.now() == 100)
        #expect(waiting.queue.first?.isLocal == true)
    }

    @Test func inTheBackgroundWithNeverOrALongGraceThePausePathRunsAfterAMinuteOfSilence() async throws {
        for grace in [LocalVoiceGrace.never, .minutes3] {
            let harness = try await Self.runOut(preferences: ListeningPreferences(localVoiceGrace: grace))
            await harness.coordinator.handle(.enteredBackground)
            await harness.advance(to: 159)
            #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
            await harness.advance(to: 160)
            #expect(harness.coordinator.snapshot.state == .paused, "\(grace)")
            #expect(harness.renderer.calls.last == .pause)
            #expect(harness.tasks.begun.count == 1)
            #expect(harness.voices.renders.isEmpty)
            #expect(harness.session.deactivations == 0)
        }
    }

    /// PLAN 6.7: the 60 s rule is the background's. In the foreground "never" waits for
    /// cloud audio however long it takes, and "3 minutes" reaches the on-device voice.
    @Test func inTheForegroundTheWaitLastsTheWholeGrace() async throws {
        let never = try await Self.runOut(preferences: ListeningPreferences(localVoiceGrace: .never))
        await never.advance(to: 1_000)
        #expect(never.coordinator.snapshot.state == .waitingForNetwork)
        #expect(never.renderer.calls.last != .pause)
        #expect(never.tasks.begun.isEmpty)

        let minutes3 = try await Self.runOut(preferences: ListeningPreferences(localVoiceGrace: .minutes3))
        await minutes3.advance(to: 279)
        #expect(minutes3.coordinator.snapshot.state == .waitingForNetwork)
        #expect(minutes3.voices.renders.isEmpty)
        await minutes3.advance(to: 280)
        #expect(minutes3.queue.first?.isLocal == true)
        #expect(minutes3.renderer.calls.last != .pause)
        #expect(minutes3.tasks.begun.isEmpty)
    }

    /// Decision 97: with Fall Back to On-Device Voice off the server voice is waited for
    /// however long it takes, also when the cloud can't play; with no server voice to use
    /// the on-device voice still reads.
    @Test func withFallBackOffTheServerVoiceIsWaitedFor() async throws {
        let off = ListeningPreferences(fallsBackToOnDeviceVoice: false)
        let harness = try await Self.runOut(preferences: off)
        #expect(harness.coordinator.graceDeadline == nil)
        await harness.advance(to: 1_000)
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
        await harness.setLink(Fixture.offline)
        await harness.setLink(PlayFirstPlaybackTests.link(.degraded, failedCheck: true))
        await harness.advance(to: 2_000)
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
        #expect(harness.voices.renders.isEmpty)
        #expect(harness.renderer.calls.last != .pause)
        // No server voice can be used: the on-device voice reads.
        await harness.setLink(LinkStatus(outlook: .unavailable(.noUsableConfig)))
        #expect(harness.queue.first?.isLocal == true)

        // Turned on during the wait: the wait's grace applies from the stall.
        let waiting = try await Self.runOut(preferences: off)
        await waiting.advance(to: 103)
        await waiting.coordinator.apply(ListeningPreferences())
        #expect(waiting.coordinator.graceDeadline == 104)
        await waiting.advance(to: 104)
        #expect(waiting.queue.first?.isLocal == true)

        // Turned off while the on-device voice stands in: it gives way to a wait.
        let standing = try await Self.runOut()
        await standing.advance(to: 104)
        #expect(standing.queue.first?.isLocal == true)
        await standing.coordinator.apply(off)
        await standing.play(item: 0)
        await standing.deliver(.finished(standing.queue[0].id))
        #expect(standing.queue.allSatisfy { !$0.isLocal })
        #expect(standing.coordinator.snapshot.state == .waitingForNetwork)
    }

    /// The minute counts from the stall: a foreground wait that has already lasted longer
    /// pauses as the app goes to the background; back in the foreground the grace goes on.
    @Test func goingToTheBackgroundAppliesTheMinuteFromTheStall() async throws {
        let late = try await Self.runOut(preferences: ListeningPreferences(localVoiceGrace: .never))
        await late.advance(to: 200)
        #expect(late.coordinator.snapshot.state == .waitingForNetwork)
        await late.coordinator.handle(.enteredBackground)
        #expect(late.coordinator.snapshot.state == .paused)
        #expect(late.renderer.calls.last == .pause)

        let back = try await Self.runOut(preferences: ListeningPreferences(localVoiceGrace: .minutes3))
        await back.advance(to: 110)
        await back.coordinator.handle(.enteredBackground)
        await back.advance(to: 130)
        await back.coordinator.handle(.enteredForeground)
        await back.advance(to: 200)
        #expect(back.coordinator.snapshot.state == .waitingForNetwork)
        await back.advance(to: 280)
        #expect(back.queue.first?.isLocal == true)
    }

    @Test func atMostOneOnDeviceSentenceWaitsInTheRendererAndTheNextIsRenderedAhead() async throws {
        let harness = Harness()
        harness.setAudio(Fixture.audio(await harness.chapter(0), localOnly: [0..<6]))
        await harness.start()
        _ = try await harness.openAndPlay()
        #expect(harness.renderer.items.count == 1)
        #expect(harness.voices.renders.count == 2)
        #expect(harness.coordinator.speech.rendered[harness.sentence(0, 1)] != nil)
        await harness.play(item: 0)
        #expect(harness.renderer.items.count == 2)
        #expect(harness.queue.filter { !$0.hasStarted && $0.isLocal }.count == 1)
        #expect(harness.voices.renders.count == 3)
    }

    @Test func theOnDeviceVoiceIsMatchedToTheLevelOfTheLastCloudPiece() async throws {
        // The cloud piece and the fake voice (0.1 RMS) both speak at -20 dBFS: no change.
        let harness = Harness(preferences: ListeningPreferences(localVoiceGrace: .immediately))
        await harness.store(chapter: 0, [0..<2], level: -20)
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.deliver(.finished(harness.queue[0].id))
        let local = try #require(harness.queue.first)
        #expect(local.isLocal)
        let gain = try #require(harness.renderer.item(local.id)?.gain)
        #expect(abs(gain - 1) < 0.001)
    }

    @Test func aQuieterOnDeviceVoiceIsRaised() async throws {
        let harness = Harness(preferences: ListeningPreferences(localVoiceGrace: .immediately))
        await harness.store(chapter: 0, [0..<2], level: -14)
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.deliver(.finished(harness.queue[0].id))
        let local = try #require(harness.queue.first)
        let gain = try #require(harness.renderer.item(local.id)?.gain)
        // 0.1 RMS is -20 dBFS; the cloud piece was at -14: +6 dB, about 2x.
        #expect(abs(gain - Float(pow(10, 6.0 / 20))) < 0.01)
    }

    @Test func playbackSwitchesBackAtTheFirstSentenceTheCloudCoversAtAnEntryPoint() async throws {
        let harness = try await Self.runOut(preferences: ListeningPreferences(localVoiceGrace: .immediately))
        let chapter = await harness.chapter(0)
        // Speaking sentence 2 on the device; sentence 3 waits in the renderer.
        await harness.play(item: 0)
        #expect(harness.queue.map(\.isLocal) == [true, true])
        let waiting = harness.queue[1].id

        // A hand-off piece arrives for sentences 4-5: sentence 3 stays on the device.
        let late = Fixture.piece(chapter, sentences: 4..<6)
        harness.pieces.add(late)
        let first = Fixture.piece(chapter, sentences: 0..<2)
        await harness.publish(Fixture.audio(chapter, stored: [first, late], revision: 2))
        #expect(harness.queue.map(\.id).contains(waiting))
        #expect(harness.queue.last?.cloudRun?.pieceID == late.id)

        // Now sentence 3 is covered at its piece's start: the waiting on-device sentence is
        // dropped before it plays and the cloud voice takes over there.
        let covering = Fixture.piece(chapter, sentences: 3..<6)
        harness.pieces.add(covering)
        harness.renderer.clearCalls()
        await harness.publish(Fixture.audio(chapter, stored: [first, covering], revision: 3))
        #expect(harness.renderer.calls.contains(.truncate(waiting, 0)))
        #expect(!harness.queue.map(\.id).contains(waiting))
        #expect(harness.queue.count == 2)
        #expect(harness.queue[1].cloudRun?.pieceID == covering.id)
        #expect(harness.queue[1].cloudRun?.plan.firstEntry == 0)
        await harness.finishAndStartNext()
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.highlighted == harness.sentence(0, 3))
        #expect(harness.playbackEvents.contains(.cloudVoiceResumed))
        #expect(harness.scheduler.lastDemand?.activity == .playing)
    }

    @Test func theCloudVoiceDoesNotTakeOverAtABareEstimate() async throws {
        let harness = try await Self.runOut(preferences: ListeningPreferences(localVoiceGrace: .immediately))
        let chapter = await harness.chapter(0)
        await harness.play(item: 0)
        // Sentences 2-5 arrive in one piece whose boundary before sentence 3 is an estimate.
        let piece = Fixture.piece(chapter, sentences: 2..<6, confidences: [1, 0.1, 1, 1])
        harness.pieces.add(piece)
        await harness.publish(Fixture.audio(chapter, stored: [Fixture.piece(chapter, sentences: 0..<2), piece], revision: 2))
        // Sentence 3 stays with the device; the cloud takes over at sentence 4.
        #expect(harness.queue[1].isLocal)
        await harness.finishAndStartNext()
        #expect(harness.queue.last?.cloudRun?.plan.firstEntry == 2)
        #expect(harness.queue.last?.cloudRun?.plan.sentences.first == 4)
    }

    @Test func aVoiceThatProducesNoAudioIsReplacedForTheSession() async throws {
        let harness = Harness(preferences: ListeningPreferences(localVoiceGrace: .immediately))
        harness.voices.setVoices([Fixture.localVoice, Fixture.betterVoice])
        harness.voices.fail(Fixture.betterVoice.id, with: .producedNoAudio)
        harness.setAudio(Fixture.audio(await harness.chapter(0), localOnly: [0..<6]))
        await harness.start()
        _ = try await harness.openAndPlay()
        let tried = harness.voices.renders.map(\.voiceID)
        #expect(tried.prefix(2) == [Fixture.betterVoice.id, Fixture.localVoice.id])
        // The next sentence goes straight to the voice that works.
        #expect(tried.dropFirst(2).allSatisfy { $0 == Fixture.localVoice.id })
        #expect(harness.coordinator.speech.excludedVoices == [Fixture.betterVoice.id])
    }

    /// A voice that produced no audio once (a watchdog timeout right after a suspension,
    /// say) is not left out until the next launch: a Play and a return to the foreground
    /// try it again (owner, 2026-12-08).
    @Test func aVoiceThatProducedNoAudioIsTriedAgainAtPlayAndInTheForeground() async throws {
        let harness = Harness(preferences: ListeningPreferences(localVoiceGrace: .immediately))
        harness.voices.setVoices([Fixture.localVoice, Fixture.betterVoice])
        harness.voices.fail(Fixture.betterVoice.id, with: .producedNoAudio)
        harness.setAudio(Fixture.audio(await harness.chapter(0), localOnly: [0..<6]))
        await harness.start()
        _ = try await harness.openAndPlay()
        #expect(harness.coordinator.speech.excludedVoices == [Fixture.betterVoice.id])

        // The voice works again; the next Play asks it first.
        harness.voices.fail(Fixture.betterVoice.id, with: nil)
        await harness.coordinator.pause()
        let rendered = harness.voices.renders.count
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.coordinator.speech.excludedVoices.isEmpty)
        #expect(harness.coordinator.speech.expectedVoice == Fixture.betterVoice)
        await harness.play(item: 0)
        for _ in 0..<3 { await harness.finishAndStartNext() }
        #expect(harness.voices.renders.dropFirst(rendered).first?.voiceID == Fixture.betterVoice.id)

        // Left out again, then back from the background: tried again.
        harness.voices.fail(Fixture.betterVoice.id, with: .producedNoAudio)
        harness.coordinator.speech.excludedVoices = [Fixture.betterVoice.id]
        await harness.coordinator.handle(.enteredBackground)
        await harness.coordinator.handle(.enteredForeground)
        #expect(harness.coordinator.speech.excludedVoices.isEmpty)
    }

    /// Nothing will come from the cloud and every voice failed (in the simulator, watchdogs
    /// that ended working voices while the main thread was held up): the wait could never
    /// end. It pauses with the error, and the next Play tries the voices again.
    @Test func everyVoiceFailingWithNothingFromTheCloudPausesWithTheErrorAndPlayTriesThemAgain() async throws {
        let harness = Harness()
        harness.voices.setVoices([Fixture.localVoice, Fixture.betterVoice])
        harness.voices.fail(Fixture.localVoice.id, with: .producedNoAudio)
        harness.voices.fail(Fixture.betterVoice.id, with: .producedNoAudio)
        await harness.start(link: LinkStatus(outlook: .unavailable(.noConfig)))
        _ = try await harness.openAndPlay()
        await harness.settle()
        #expect(harness.coordinator.speech.excludedVoices == [Fixture.localVoice.id, Fixture.betterVoice.id])
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.coordinator.snapshot.lastError == .noVoiceAvailable)
        #expect(harness.coordinator.waitingSince == nil)

        // The voices work again: Play reads.
        harness.voices.fail(Fixture.localVoice.id, with: nil)
        harness.voices.fail(Fixture.betterVoice.id, with: nil)
        #expect(try await harness.coordinator.play() == .onDeviceVoice)
        await harness.settle()
        try #require(harness.queue.first?.isLocal == true)
        #expect(harness.coordinator.snapshot.lastError == nil)
        await harness.play(item: 0)
        #expect(harness.coordinator.snapshot.state == .onDeviceVoice)
    }

    @Test func aStaleVoiceIdentifierMeansChoosingAgain() async throws {
        let harness = Harness(preferences: ListeningPreferences(localVoiceGrace: .immediately, localVoiceID: Fixture.betterVoice.id))
        harness.voices.setVoices([Fixture.localVoice, Fixture.betterVoice])
        harness.voices.fail(Fixture.betterVoice.id, with: .voiceNotInstalled)
        harness.setAudio(Fixture.audio(await harness.chapter(0), localOnly: [0..<6]))
        await harness.start()
        _ = try await harness.openAndPlay()
        #expect(harness.voices.renders.prefix(2).map(\.voiceID) == [Fixture.betterVoice.id, Fixture.localVoice.id])
        #expect(harness.queue.first?.isLocal == true)
        // Not a broken voice: it is not excluded for the session.
        #expect(harness.coordinator.speech.excludedVoices.isEmpty)
    }

    @Test func aSentenceWithNothingToSayIsPassedOver() async throws {
        let harness = Harness()
        let chapter = await harness.chapter(0)
        harness.voices.fail(text: chapter.sentences[0].ttsText, with: .nothingToSay)
        harness.setAudio(Fixture.audio(chapter, localOnly: [0..<6]))
        await harness.start()
        _ = try await harness.openAndPlay()
        #expect(harness.coordinator.speech.nothingToSay.contains(harness.sentence(0, 0)))
        #expect(harness.queue.first?.sentences == [harness.sentence(0, 1)])
        #expect(harness.coordinator.speech.excludedVoices.isEmpty)
    }

    /// The rules changed: a sentence the voice had nothing to say for may have something
    /// now, so it is asked again.
    @Test func aRulesChangeForgetsTheSentencesWithNothingToSay() async throws {
        let harness = Harness()
        let chapter = await harness.chapter(0)
        harness.voices.fail(text: chapter.sentences[0].ttsText, with: .nothingToSay)
        harness.setAudio(Fixture.audio(chapter, localOnly: [0..<6]))
        await harness.start()
        _ = try await harness.openAndPlay()
        #expect(harness.coordinator.speech.nothingToSay.contains(harness.sentence(0, 0)))
        harness.voices.fail(text: chapter.sentences[0].ttsText, with: nil)
        await harness.coordinator.handleTextChange(.rulesChanged(bookID: nil))
        await harness.settle()
        #expect(harness.coordinator.speech.nothingToSay.isEmpty)
        try await harness.coordinator.seek(to: TextPosition(chapterIndex: 0, utf16Offset: 0))
        await harness.settle()
        #expect(harness.queue.first?.sentences == [harness.sentence(0, 0)])
    }

    /// Another on-device voice picked: the next sentence is the new voice's, also when the
    /// old voice had rendered it ahead or queued it.
    @Test func anotherOnDeviceVoicePickedSpeaksFromTheNextSentence() async throws {
        let picked = ListeningPreferences(localVoiceID: Fixture.localVoice.id)
        let harness = Harness(preferences: picked)
        harness.voices.setVoices([Fixture.localVoice, Fixture.betterVoice])
        harness.setAudio(Fixture.audio(await harness.chapter(0), localOnly: [0..<6]))
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        #expect(harness.queue.count == 2)
        #expect(harness.coordinator.speech.rendered[harness.sentence(0, 2)] != nil)

        var better = picked
        better.localVoiceID = Fixture.betterVoice.id
        await harness.coordinator.apply(better)
        await harness.settle()
        func voice(_ item: QueuedItem) -> String? {
            if case .local(let local) = item.content { return local.voice.id }
            return nil
        }
        #expect(harness.queue.map(voice) == [Fixture.localVoice.id, Fixture.betterVoice.id])
        #expect(harness.queue.map(\.sentences) == [[harness.sentence(0, 0)], [harness.sentence(0, 1)]])
        #expect(harness.coordinator.speech.rendered.values.allSatisfy { $0.voice.id == Fixture.betterVoice.id })
    }

    /// The installed voices are read when a book opens, on return to the foreground and
    /// when a voice id went stale, not for every sentence.
    @Test func theInstalledVoicesAreNotListedForEverySentence() async throws {
        let harness = Harness()
        harness.setAudio(Fixture.audio(await harness.chapter(0), localOnly: [0..<6]))
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        await harness.settle()
        let listings = harness.voices.listings
        _ = try await harness.coordinator.play()
        await harness.settle()
        await harness.play(item: 0)
        await harness.finishAndStartNext()
        #expect(harness.voices.renders.count >= 4)
        #expect(harness.voices.listings == listings)
        await harness.coordinator.handle(.enteredForeground)
        await harness.settle()
        #expect(harness.voices.listings == listings + 1)
    }

    @Test func aStallIsWaitingForTheNetworkUntilTheAudioComesBack() async throws {
        let harness = Harness()
        let chapter = await harness.chapter(0)
        harness.setAudio(Fixture.audio(chapter, arriving: [Fixture.arriving(chapter, sentences: 0..<6)]))
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.advance(to: 101)
        await harness.deliver(.stalled(harness.queue[0].id))
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
        #expect(harness.scheduler.lastDemand?.activity == .waitingForNetwork(since: 101))
        #expect(harness.nowPlaying.infos.last?.state == .buffering)
        #expect(harness.coordinator.boundaryDeadline == nil)
        await harness.deliver(.recovered(harness.queue[0].id))
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.scheduler.lastDemand?.activity == .playing)
        #expect(harness.coordinator.boundaryDeadline != nil)
    }

    @Test func withNothingToExpectTheOnDeviceVoiceFollowsTheStoredAudioWithoutAWait() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<2])
        await harness.start(link: LinkStatus(outlook: .unavailable(.onDeviceVoiceChosen)))
        #expect(try await harness.openAndPlay() == .cloudAudio)
        // Queued behind the stored audio while it plays: no gap, no waiting.
        #expect(harness.queue.map(\.isLocal) == [false, true])
        await harness.play(item: 0)
        await harness.finishAndStartNext()
        #expect(harness.coordinator.snapshot.state == .onDeviceVoice)
        #expect(!harness.playbackEvents.contains(.waitingForNetwork))
    }

    /// The once-a-second refresh keeps the on-device playhead current for a hand-back
    /// piece: with no cloud audio to expect it ends with the stay ramp, and it comes back
    /// when the cloud can play again.
    @Test func theOnDeviceVoicesRefreshRunsOnlyWhileACloudPieceMayCome() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<2])
        await harness.start(link: LinkStatus(outlook: .unavailable(.noConfig)))
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.finishAndStartNext()
        #expect(harness.coordinator.snapshot.state == .onDeviceVoice)
        for _ in 0..<80 { await harness.advance(by: 1) }
        #expect(harness.coordinator.stayRefreshDeadline == nil)
        await harness.setLink(LinkStatus(outlook: .expected))
        #expect(harness.coordinator.stayRefreshDeadline == harness.clock.now() + 1)
    }

    @Test func whileTheDeviceSpeaksTheCloudVoiceIsNotEnteredBeforeAnEntryPoint() async throws {
        let harness = try await Self.runOut(preferences: ListeningPreferences(localVoiceGrace: .immediately))
        let chapter = await harness.chapter(0)
        await harness.play(item: 0)
        // The cloud piece's boundary before sentence 3 is an estimate; sentence 4's is a
        // detected silence: sentences 2 and 3 are one unit.
        let piece = Fixture.piece(chapter, sentences: 2..<6, confidences: [1, 0.1, 1, 1])
        harness.pieces.add(piece)
        await harness.publish(Fixture.audio(chapter, stored: [Fixture.piece(chapter, sentences: 0..<2), piece], revision: 2))
        // Sentence 3 is queued on the device; the cloud voice may not start early, at the
        // piece's start, to reach it: sentence 2 would be said twice.
        #expect(!harness.queue.contains { $0.cloudRun?.plan.sentences.contains(3) == true })
        await harness.finishAndStartNext()
        #expect(harness.queue.map(\.isLocal) == [true, false])
        #expect(harness.queue[0].sentences == [harness.sentence(0, 3)])
        #expect(harness.queue[1].cloudRun?.plan.sentences == [4, 5])
    }

    /// Decision 83, the hand-back rule: after a hand-off the cloud voice takes over again
    /// only at a piece's first sentence or at a pause the aligner detected, never at an
    /// estimate `boundedUnits` promoted (decision 81), where the cut could fall inside a
    /// word. A voice whose pauses go undetected leaves the on-device voice reading to the
    /// end of the piece; the next piece is taken at its start.
    @Test func theCloudVoiceDoesNotTakeOverAtAPromotedEstimate() async throws {
        let harness = Harness(
            chapters: [Fixture.chapter(0, paragraphs: [4, 4])], preferences: ListeningPreferences(localVoiceGrace: .immediately))
        await harness.store(chapter: 0, [0..<2])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.deliver(.finished(harness.queue[0].id))
        let chapter = await harness.chapter(0)
        await harness.play(item: 0)
        #expect(harness.queue.first?.isLocal == true)
        // Sentences 2-5 in one piece whose only detected pause is its start: `boundedUnits`
        // makes sentence 4 an entry point at an estimate. Sentences 6-7 follow in another.
        let piece = Fixture.piece(chapter, sentences: 2..<6, confidences: [1, 0, 0, 0])
        let next = Fixture.piece(chapter, sentences: 6..<8)
        harness.pieces.add(piece)
        harness.pieces.add(next)
        #expect(PieceLayout(stored: piece.piece, configID: Fixture.configID).entryPoints == [true, false, true, false])
        await harness.publish(Fixture.audio(chapter, stored: [Fixture.piece(chapter, sentences: 0..<2), piece, next], revision: 2))
        var spokenOnDevice: [Int] = []
        while let first = harness.queue.first, first.isLocal, spokenOnDevice.count < 8 {
            spokenOnDevice += first.sentences.map(\.sentenceIndex)
            await harness.finishAndStartNext()
        }
        #expect(spokenOnDevice == [2, 3, 4, 5])
        let plan = try #require(harness.queue.first?.cloudRun?.plan)
        #expect(plan.sentences == [6, 7])
        #expect(plan.startSample == 0)
        #expect(plan.fadeInSamples == 0)
    }

    @Test func aRenderForAQueueThatWasThrownAwayIsDropped() async throws {
        let harness = Harness()
        let chapter = await harness.chapter(0)
        harness.voices.hold(true)
        harness.voices.ignoreCancellation()
        harness.setAudio(Fixture.audio(chapter, localOnly: [0..<6]))
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID)
        _ = try await harness.coordinator.play()
        await harness.waitUntil { harness.voices.heldCount == 1 }
        try await harness.coordinator.seek(SeekRequest(amount: 3, unit: .sentence, direction: .forward))
        await harness.settleGate()
        await harness.waitUntil { harness.voices.heldCount == 2 }
        harness.voices.hold(false)
        harness.voices.release()
        await harness.settle()
        // Sentence 0 was rendered for the queue the seek threw away: neither queued nor kept.
        #expect(harness.coordinator.speech.rendered[harness.sentence(0, 0)] == nil)
        #expect(harness.queue.first?.sentences == [harness.sentence(0, 3)])
        #expect(!harness.queue.contains { $0.sentences == [harness.sentence(0, 0)] })
    }

    /// A seek is the listener's command (decision 84): a wait it lands in runs from the
    /// seek, for When You Play or Jump's 10 s, also when it comes during a wait (before
    /// decision 84 the wait ran from the stall, so after a run of seeks into holes the
    /// on-device voice could speak at once).
    @Test func theWaitRunsFromTheLastSeekThatLeftNothingToPlay() async throws {
        let harness = try await Self.runOut()
        #expect(harness.coordinator.graceDeadline == 104)
        await harness.advance(to: 102)
        try await harness.coordinator.seek(SeekRequest(amount: 2, unit: .sentence, direction: .forward))
        await harness.settle()
        #expect(harness.coordinator.snapshot.state == .waitingForNetwork)
        #expect(harness.coordinator.graceDeadline == 112)
        await harness.advance(to: 103)
        try await harness.coordinator.seek(SeekRequest(amount: 1, unit: .sentence, direction: .forward))
        await harness.settle()
        #expect(harness.coordinator.graceDeadline == 113)
        await harness.advance(to: 112.9)
        #expect(harness.voices.renders.isEmpty)
        await harness.advance(to: 113)
        #expect(harness.queue.first?.isLocal == true)
    }

    @Test func aStallThatEndsTheResponseCountsTheWaitFromTheStall() async throws {
        let harness = Harness()
        let chapter = await harness.chapter(0)
        harness.setAudio(Fixture.audio(chapter, arriving: [Fixture.arriving(chapter, sentences: 0..<3)]))
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.advance(to: 101)
        await harness.deliver(.stalled(harness.queue[0].id))
        await harness.advance(to: 103)
        // The response never delivered more; the item ends while stalled.
        await harness.deliver(.finished(harness.queue[0].id))
        #expect(harness.scheduler.lastDemand?.activity == .waitingForNetwork(since: 101))
        #expect(harness.coordinator.graceDeadline == 105)
    }

    @Test func whenTheCloudBecomesUnavailableTheOnDeviceVoiceQueuesBehindWhatPlays() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<2])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        #expect(harness.queue.map(\.isLocal) == [false])
        await harness.setLink(LinkStatus(outlook: .unavailable(.noUsableConfig)))
        #expect(harness.queue.map(\.isLocal) == [false, true])
        #expect(harness.queue[1].sentences == [harness.sentence(0, 2)])
    }

    // MARK: - A download plays (Play First, FINAL v4: hand-offs generalized)

    @Test func theOnDeviceVoiceGivesWayToADownloadAtTheNextSentenceBoundary() async throws {
        let harness = try await Self.runOut()
        await harness.advance(to: 104)
        #expect(harness.queue.first?.isLocal == true)
        await harness.play(item: 0)
        await harness.settle()
        // A download of sentences 3-5 appears while the on-device voice speaks sentence 2:
        // the on-device sentence queued behind it gives way, with no wait.
        let chapter = await harness.chapter(0)
        let download = await harness.storeDownload(chapter: 0, [3..<6])
        await harness.publish(Fixture.audio(
            chapter, stored: [Fixture.piece(chapter, sentences: 0..<2)], revision: 2, fallbacks: [download.coverage]))
        #expect(harness.queue.count == 2)
        #expect(harness.queue[0].isLocal)
        #expect(harness.queue[1].cloudRun?.pieceID == download.records[0].id)
        #expect(harness.queue[1].cloudRun?.plan.sentences == [3, 4, 5])
        await harness.finishAndStartNext()
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(harness.coordinator.graceDeadline == nil)
        #expect(harness.highlighted == harness.sentence(0, 3))
    }

    @Test func aDownloadTakesOverOnlyAtAnEntryPointBehindALowerSource() async throws {
        let harness = try await Self.runOut()
        await harness.advance(to: 104)
        await harness.play(item: 0)
        // The download's piece starts at sentence 2, which plays already; sentence 3 has no
        // detected silence in it, so the on-device voice goes on until sentence 4.
        let chapter = await harness.chapter(0)
        let piece = Fixture.piece(chapter, sentences: 2..<6, confidences: [1, 0.2, 1, 1], fingerprint: Fixture.downloadVoice)
        harness.pieces.add(piece)
        await harness.publish(Fixture.audio(
            chapter, stored: [Fixture.piece(chapter, sentences: 0..<2)], revision: 2,
            fallbacks: [Fixture.download(chapter, pieces: [piece])]))
        #expect(harness.queue[1].isLocal)
        #expect(harness.queue[1].sentences == [harness.sentence(0, 3)])
        await harness.finishAndStartNext()
        #expect(harness.queue.last?.cloudRun?.pieceID == piece.id)
        #expect(harness.queue.last?.cloudRun?.plan.sentences.first == 4)
    }
}
