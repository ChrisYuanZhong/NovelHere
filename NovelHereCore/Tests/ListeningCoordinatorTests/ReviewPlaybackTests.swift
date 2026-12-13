import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// Review probes (playback, position, lifecycle), kept as regression tests. Each test states
/// the behavior PLAN asks for; a failure is a defect. Where a fix changed what the probe
/// had assumed (a highlight unit, no fade over silence), the probe says so.
@MainActor @Suite struct ReviewPlaybackTests {
    // MARK: - Seeks inside a skip unit (PLAN 6.4 rule 3, 6.9, 6.11)

    /// PLAN 6.4: sentences separated by a low-confidence boundary are one skip unit. "下一句"
    /// pressed three times from sentence 0 must get past the unit {0, 1}.
    @Test func nextSentenceInsideALowConfidenceUnitMovesForward() async throws {
        let harness = Harness()
        // Sentence 1 starts at a bare estimate: sentences 0 and 1 are one unit.
        await harness.store(chapter: 0, [0..<6], confidences: [[1, 0.2, 1, 1, 1, 1]])
        await harness.start()
        _ = try await harness.openAndPlay(at: .chapter(0))
        await harness.play(item: 0)
        #expect(harness.highlighted == harness.sentence(0, 0))
        for _ in 0..<3 {
            try await harness.coordinator.seek(SeekRequest(amount: 1, unit: .sentence, direction: .forward))
            await harness.settle()
            await harness.play(item: 0)
        }
        let highlighted = try #require(harness.highlighted)
        #expect(highlighted >= harness.sentence(0, 2), "three next-sentence presses ended at \(highlighted)")
    }

    /// PLAN 6.9 / SeekUnits: a forward skip lands after the current sentence. In a piece
    /// that could not be aligned only the piece start is a detected entry point; no unit
    /// lasts more than two sentences all the same (decision 81, `PieceLayout.boundedUnits`),
    /// so the piece's units are {0, 1}, {2, 3}, {4, 5}, each highlighted whole; a skip
    /// forward inside the last one goes on to the next piece, never back to its start.
    @Test func aForwardSkipNeverLandsBehindTheSentencePlaying() async throws {
        let harness = Harness(chapters: [Fixture.chapter(0, paragraphs: [4, 4])])
        let chapter = await harness.chapter(0)
        let unaligned = Fixture.piece(chapter, sentences: 0..<6, aligned: false)
        let next = Fixture.piece(chapter, sentences: 6..<8)
        harness.pieces.add(unaligned)
        harness.pieces.add(next)
        harness.setAudio(Fixture.audio(chapter, stored: [unaligned, next]))
        await harness.start()
        _ = try await harness.openAndPlay(at: .chapter(0))
        await harness.play(item: 0)
        // 9 s into the piece; the stay refresh reads the position.
        harness.renderer.setPosition(RenderPosition(item: harness.queue[0].id, sample: CanonicalAudio.sampleCount(forSeconds: 9)))
        await harness.advance(by: 1)
        let before = try #require(harness.highlighted)
        #expect(before == harness.sentence(0, 4))
        let range = try #require(harness.coordinator.snapshot.sentence?.utf16Range)
        #expect(range == chapter.sentences[4].sentence.range.lowerBound..<chapter.sentences[5].sentence.range.upperBound)

        try await harness.coordinator.seek(SeekRequest(amount: 2, unit: .second, direction: .forward))
        await harness.settle()
        await harness.play(item: 0)
        let after = try #require(harness.highlighted)
        #expect(after > before, "skip forward from \(before) landed at \(after)")
        #expect(harness.queue.first?.cloudRun?.pieceID == next.id, "audio re-entered the piece that was playing")
    }

    /// "下一句" counts units: two presses from the unit {0, 1} get past {2}.
    @Test func sentenceStepsCountUnits() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<6], confidences: [[1, 0.2, 1, 1, 1, 1]])
        await harness.start()
        _ = try await harness.openAndPlay(at: .chapter(0))
        await harness.play(item: 0)
        try await harness.coordinator.seek(SeekRequest(amount: 2, unit: .sentence, direction: .forward))
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(0, 3))
        // Back two units from 3: {2}, then {0, 1}, which plays from its start.
        try await harness.coordinator.seek(SeekRequest(amount: 2, unit: .sentence, direction: .backward))
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(0, 0))
        #expect(harness.queue.first?.cloudRun?.plan.firstEntry == 0)
        // One back from inside the unit {0, 1}, while sentence 1 is heard: the unit before,
        // here none, so the start of the book.
        await harness.play(item: 0, atSeconds: 2.5)
        await harness.advance(by: 1)
        #expect(harness.highlighted == harness.sentence(0, 0))
        try await harness.coordinator.seek(SeekRequest(amount: 1, unit: .sentence, direction: .backward))
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(0, 0))
    }

    // MARK: - Front matter (PLAN 6.11)

    /// "Front matter is skipped when listening from the start": a tap ("从这里朗读") in the
    /// preface is not listening from the start and plays the preface.
    @Test func aTapInFrontMatterPlaysThere() async throws {
        let harness = Harness(chapters: [
            Fixture.chapter(0, paragraphs: [3], frontMatter: true), Fixture.chapter(1, paragraphs: [3]),
        ], preferences: ListeningPreferences(skipsFrontMatter: true))
        await harness.store(chapter: 0, [0..<3])
        await harness.store(chapter: 1, [0..<3])
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID)
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(1, 0))

        let preface = await harness.chapter(0)
        try await harness.coordinator.seek(
            to: TextPosition(chapterIndex: 0, utf16Offset: preface.sentences[1].sentence.range.lowerBound))
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(0, 1))
    }

    /// Chapter steps still pass over front matter, as continuous playback does.
    @Test func aChapterStepPassesOverFrontMatter() async throws {
        let harness = Harness(chapters: [
            Fixture.chapter(0, paragraphs: [2]), Fixture.chapter(1, paragraphs: [2], frontMatter: true),
            Fixture.chapter(2, paragraphs: [2]),
        ], preferences: ListeningPreferences(skipsFrontMatter: true))
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .chapter(0))
        try await harness.coordinator.seek(SeekRequest(amount: 1, unit: .chapter, direction: .forward))
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(2, 0))
    }

    // MARK: - Opening from a canceled task (PLAN 6.11 position, PLAN 7)

    /// A book opened from a task that was canceled (a SwiftUI `.task` that ended, a second
    /// tap) resumes at its stored position, and listening on keeps it: the command runs
    /// whole, its storage reads are not canceled with the caller.
    @Test func anOpenFromACanceledTaskResumesAtTheStoredPosition() async throws {
        let positions = MemoryPositions()
        let harness = Harness(chapters: (0..<3).map { Fixture.chapter($0, paragraphs: [2]) }, positions: positions)
        for chapter in 0..<3 { await harness.store(chapter: chapter, [0..<2]) }
        let chapter2 = await harness.chapter(2)
        positions.set(
            StoredListeningPosition(
                position: TextPosition(chapterIndex: 2, utf16Offset: chapter2.sentences[1].sentence.range.lowerBound),
                chapterTextHash: chapter2.textHash),
            bookID: Fixture.bookID)
        await harness.start()
        let coordinator = harness.coordinator!
        let open = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            try await coordinator.open(bookID: Fixture.bookID, at: .resume)
        }
        try await open.value
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(2, 1))
        _ = try await harness.coordinator.play()
        await harness.settle()
        await harness.coordinator.pause()
        await harness.coordinator.positionWriter.flushed()
        #expect(positions.saves.last?.position.chapterIndex == 2)
    }

    /// A position that cannot be read is not "no position": the open fails, the book that
    /// was open plays on, and nothing is written over the stored position.
    @Test func anOpenWhoseStoredPositionCannotBeReadFailsAndChangesNothing() async throws {
        let positions = MemoryPositions()
        let harness = Harness(positions: positions)
        harness.text.add(
            bookID: "other", metadata: BookMetadata(title: "另一本", author: nil, language: "zh-CN"),
            chapters: [Fixture.chapter(0, paragraphs: [3]), Fixture.chapter(1, paragraphs: [3])])
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay(at: .chapter(0))
        await harness.play(item: 0)
        let saves = positions.saves.count
        positions.failReads(true)
        harness.renderer.clearCalls()
        await #expect(throws: PlaybackError.bookUnavailable(.storage)) {
            try await harness.coordinator.open(bookID: "other", at: .resume)
        }
        await harness.settle()
        #expect(harness.coordinator.snapshot.book?.bookID == Fixture.bookID)
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(!harness.renderer.calls.contains(.pause) && !harness.renderer.calls.contains(.stop))
        #expect(harness.coordinator.snapshot.lastError == .bookUnavailable(.storage))
        await harness.coordinator.positionWriter.flushed()
        #expect(positions.saves.count == saves)
    }

    // MARK: - The sleep timer's chapter end (PLAN 6.9)

    /// Three chapters of two sentences, one stored piece each.
    static func sleepHarness() async -> (Harness, [[PieceRecord]]) {
        let harness = Harness(chapters: (0..<3).map { Fixture.chapter($0, paragraphs: [2]) })
        var records: [[PieceRecord]] = []
        for chapter in 0..<3 { records.append(await harness.store(chapter: chapter, [0..<2])) }
        await harness.start()
        return (harness, records)
    }

    /// The timer stops at the end of the chapter: nothing of the next chapter is played, and
    /// the position saved is the next chapter's start. Nothing is audible once the last item
    /// has played out, so the pause comes at once (the probe looked at a fade over silence,
    /// during which the next chapter was queued into a playing renderer); audio the
    /// scheduler sends afterward goes into the paused renderer, ready for a resume.
    @Test func nothingOfTheNextChapterPlaysAfterTheChapterEnd() async throws {
        let (harness, records) = await Self.sleepHarness()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.coordinator.setSleepTimer(.endOfChapter)
        harness.renderer.clearCalls()
        await harness.deliver(.finished(harness.queue[0].id))
        #expect(harness.queue.isEmpty)
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.renderer.calls.first == .pause)

        // A scheduler event for the next chapter (a piece stored ahead) arrives.
        let next = await harness.chapter(1)
        await harness.publish(Fixture.audio(next, stored: records[1], revision: 2))
        await harness.advance(by: JoinPolicy.fadeOutSeconds + 1)
        #expect(!harness.renderer.calls.contains(.play), "the next chapter played")
        #expect(harness.coordinator.snapshot.state == .paused)
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.saves.last?.position == TextPosition(chapterIndex: 1, utf16Offset: 0))
    }

    /// Play after the chapter end goes on with the next chapter. (The probe pressed play
    /// during the fade there no longer is, and found playback "playing" with nothing queued.)
    @Test func playAfterTheChapterEndGoesOn() async throws {
        let (harness, _) = await Self.sleepHarness()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.coordinator.setSleepTimer(.endOfChapter)
        await harness.deliver(.finished(harness.queue[0].id))
        harness.renderer.clearCalls()

        let started = try await harness.coordinator.play()
        await harness.settle()
        #expect(started == .cloudAudio, "play committed to \(started)")
        #expect(harness.renderer.calls.contains(.play))
        try #require(harness.queue.first?.chapterIndex == 1, "nothing queued after play")
        await harness.play(item: 0)
        await harness.advance(by: JoinPolicy.fadeOutSeconds + 1)
        #expect(harness.coordinator.snapshot.state == .playing, "state \(harness.coordinator.snapshot.state)")
        #expect(harness.coordinator.snapshot.sleepTimer == nil)
    }

    /// Play at the end of the book plays the last sentence again (as a play after the end
    /// does), not a silent "loading" that never ends. (The probe pressed play during the
    /// end-of-book fade there no longer is.)
    @Test func playAtTheEndOfTheBookGoesOn() async throws {
        let (harness, _) = await Self.sleepHarness()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .chapter(2))
        _ = try await harness.coordinator.play()
        await harness.settle()
        await harness.play(item: 0)
        await harness.deliver(.finished(harness.queue[0].id))
        #expect(harness.playbackEvents.contains(.endOfBook))
        #expect(harness.coordinator.snapshot.state == .ended)

        #expect(try await harness.coordinator.play() == .cloudAudio)
        await harness.settle()
        try #require(!harness.queue.isEmpty, "nothing queued after play")
        await harness.play(item: 0)
        await harness.advance(by: JoinPolicy.fadeOutSeconds + 1)
        let state = harness.coordinator.snapshot.state
        #expect(state == .playing, "after play at the end of the book the state is \(state)")
    }

    /// A minutes timer whose fade is under way when the book ends: ended, the level back.
    @Test func theBookEndingDuringTheMinutesFadeEndsIt() async throws {
        let (harness, _) = await Self.sleepHarness()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .chapter(2))
        _ = try await harness.coordinator.play()
        await harness.settle()
        await harness.play(item: 0)
        await harness.coordinator.setSleepTimer(.minutes(1))
        await harness.advance(by: 60)
        #expect(harness.renderer.calls.last == .setOutputGain(0, JoinPolicy.fadeOutSeconds))
        harness.renderer.clearCalls()
        await harness.deliver(.finished(harness.queue[0].id))
        #expect(harness.coordinator.snapshot.state == .ended)
        #expect(harness.renderer.calls.first == .setOutputGain(1, 0))
        #expect(harness.coordinator.fade == nil)
    }

    // MARK: - Highlight against piece timing (PLAN 6.4, 6.7 rule 5)

    /// "Highlight and skip inside an unfinished response use estimates and are finalized by
    /// §6.4 when it ends": once the response ends, the highlight follows the final offsets,
    /// also after the stay ramp (when no 1 s refresh reads the position).
    @Test func theHighlightFollowsTheFinalOffsetsOnceTheResponseEnds() async throws {
        let harness = Harness()
        let chapter = await harness.chapter(0)
        let id = UUID()
        let estimates = [0.13, 4.13, 8.13, 12.13, 16.13, 20.13].enumerated().map {
            StoredPiece.SentenceOffset(time: $0.element, confidence: $0.offset == 0 ? 1 : 0)
        }
        harness.setAudio(Fixture.audio(chapter, arriving: [Fixture.arriving(chapter, sentences: 0..<6, offsets: estimates, id: id)]))
        await harness.start()
        _ = try await harness.openAndPlay(at: .chapter(0))
        await harness.play(item: 0, atSeconds: 0.5)
        // Past the stay ramp (75 s): the demand is no longer refreshed every second.
        for _ in 0..<80 { await harness.advance(by: 1) }
        #expect(harness.coordinator.stayRefreshDeadline == nil)
        // The response underruns at 1 s and its audio comes back (the position is read then).
        harness.renderer.setPosition(RenderPosition(item: harness.queue[0].id, sample: CanonicalAudio.sampleCount(forSeconds: 1)))
        await harness.deliver(.stalled(harness.queue[0].id))
        await harness.deliver(.recovered(harness.queue[0].id))

        // The response ends: its sentences are 2 s each, not the 4 s estimated.
        var record = Fixture.piece(chapter, sentences: 0..<6, seconds: 2)
        record.piece.id = id
        harness.pieces.add(record)
        await harness.publish(Fixture.audio(chapter, stored: [record], revision: 2))
        #expect(harness.queue.first?.cloudRun?.layout.isArriving == false)

        // 0.6 s into sentence 1 by the final offsets (it starts at 2.13 s).
        harness.renderer.setPosition(RenderPosition(item: harness.queue[0].id, sample: CanonicalAudio.sampleCount(forSeconds: 2.73)))
        await harness.advance(by: 1.73)
        #expect(harness.highlighted == harness.sentence(0, 1), "highlight still on \(String(describing: harness.highlighted))")
    }

    // MARK: - Hand-off lead (PLAN 6.7 hand-off step 1)

    /// The scheduler aims the hand-off piece at "the first sentence that begins at least
    /// the lead from now", from the on-device playhead in the demand. Past the stay ramp the
    /// demand must still say how much of the sentence is left, not what was left when it began.
    @Test func theOnDevicePlayheadInTheDemandIsCurrentInsideASentence() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<2])
        await harness.start()
        _ = try await harness.openAndPlay(at: .chapter(0))
        await harness.play(item: 0)
        for _ in 0..<80 { await harness.advance(by: 1) }
        await harness.deliver(.finished(harness.queue[0].id))
        await harness.advance(by: 4)
        #expect(harness.queue.first?.isLocal == true)
        await harness.play(item: 0)
        guard case .localVoice(let atStart) = harness.scheduler.lastDemand?.activity else {
            Issue.record("the on-device voice speaks")
            return
        }
        // 1 s into the on-device sentence.
        harness.renderer.setPosition(RenderPosition(item: harness.queue[0].id, sample: CanonicalAudio.sampleCount(forSeconds: 1)))
        await harness.advance(by: 1)
        guard case .localVoice(let now) = harness.scheduler.lastDemand?.activity else {
            Issue.record("the on-device voice speaks")
            return
        }
        #expect(abs(now.remainingSeconds - (atStart.remainingSeconds - 1)) <= 0.5,
                "demand says \(now.remainingSeconds) s left of a \(atStart.remainingSeconds) s sentence after 1 s")
    }

    // MARK: - Gain matching (PLAN 6.7 hand-off step 5)

    /// "Local audio is gain-matched to the cloud voice": also when the on-device voice
    /// speaks before any cloud piece was heard in this process (a cold start into a hole),
    /// with the cloud voice's stored pieces of the chapter right behind it.
    @Test func theOnDeviceVoiceIsMatchedBeforeAnyCloudPieceWasHeard() async throws {
        let harness = Harness()
        // Sentences 3-5 stored, 12 dB louder than the on-device voice (-20 dBFS).
        await harness.store(chapter: 0, [3..<6], level: -8)
        await harness.start()
        _ = try await harness.openAndPlay(at: .chapter(0))
        // The play's wait (decision 84), then the on-device voice.
        await harness.advance(by: try #require(ListeningPreferences().playStartGrace.seconds))
        let local = try #require(harness.queue.first { $0.isLocal })
        let gain = try #require(harness.renderer.item(local.id)?.gain)
        #expect(abs(gain - Float(pow(10, 12.0 / 20))) < 0.05, "on-device gain \(gain) before the cloud voice at -8 dBFS")
    }

    // MARK: - The on-device voice next to the cloud voice (PLAN 6.7 hand-off step 2)

    /// An on-device sentence that ends with sentence-final punctuation is followed by the
    /// fixed gap, whatever the voice ends it with (decision 86: nothing is measured); one cut
    /// short (no sentence-final punctuation) is as the voice rendered it.
    @Test func anOnDeviceSentenceIsFollowedByTheFixedGap() {
        let gap = CanonicalAudio.sampleCount(forSeconds: JoinPolicy.localSentenceGapSeconds)
        #expect(gap == 4_560)
        let speech = [Float](repeating: 0.1, count: 24_000)
        let tails: [(String, [Float])] = [
            ("its own silence (Tingting: 0.19 s)", [Float](repeating: 0, count: 4_560)),
            ("no silence", []),
            ("a breath above -50 dBFS", [Float](repeating: 0.01, count: 7_200)),
            ("a noise floor", (0..<7_200).map { $0 % 2 == 0 ? 0.005 : -0.005 }),
            ("a long silence", [Float](repeating: 0, count: 24_000)),
        ]
        for (name, tail) in tails {
            let rendered = PCMChunk(startSample: 480, samples: speech + tail)
            for text in ["天气又阴晦了。", "“天气又阴晦了！”", "Is it?"] {
                let given = LocalSpeech.withSentenceGap(rendered, after: text)
                #expect(given.startSample == rendered.startSample, "\(name), \(text)")
                #expect(given.samples == rendered.samples + [Float](repeating: 0, count: gap), "\(name), \(text)")
            }
            #expect(LocalSpeech.withSentenceGap(rendered, after: "冷风吹进船舱中，") == rendered, "\(name)")
        }
    }

    /// Back to the cloud voice inside a paragraph: the cloud piece keeps its lead, since no
    /// cloud padding came before it to make up for.
    @Test func theCloudVoiceAfterAnOnDeviceSentenceKeepsItsLead() async throws {
        let harness = try await HandOffTests.runOut(preferences: ListeningPreferences(localVoiceGrace: .immediately))
        let chapter = await harness.chapter(0)
        await harness.play(item: 0)
        #expect(harness.queue.map(\.isLocal) == [true, true])
        let piece = Fixture.piece(chapter, sentences: 4..<6)
        harness.pieces.add(piece)
        await harness.publish(Fixture.audio(chapter, stored: [Fixture.piece(chapter, sentences: 0..<2), piece], revision: 2))
        let cloud = try #require(harness.queue.last?.cloudRun)
        #expect(cloud.plan.sentences.first == 4)
        #expect(cloud.plan.startSample == 0)
    }

    // MARK: - Opening during an interruption (PLAN 7)

    /// "Opening the app never starts audio: `open` leaves playback paused." A book opened
    /// while a call interrupts the one that was playing stays paused when the call ends.
    @Test func aBookOpenedDuringAnInterruptionDoesNotStartWhenItEnds() async throws {
        let harness = Harness()
        harness.text.add(
            bookID: "other", metadata: BookMetadata(title: "另一本", author: nil, language: "zh-CN"),
            chapters: [Fixture.chapter(0, paragraphs: [3])])
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay(at: .chapter(0))
        await harness.play(item: 0)
        await harness.coordinator.handle(.interruptionBegan())
        try await harness.coordinator.open(bookID: "other")
        await harness.settle()
        #expect(harness.coordinator.snapshot.state == .paused)
        harness.renderer.clearCalls()
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        await harness.settle()
        #expect(!harness.renderer.calls.contains(.play), "the book opened during the call started playing")
        #expect(harness.coordinator.snapshot.state == .paused, "state \(harness.coordinator.snapshot.state)")
    }
}
