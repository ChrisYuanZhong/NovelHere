import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSConfig
import TTSControl
import TTSPlanning
@testable import ListeningScheduler

// Decision 78: one answer judged "cut" never stalls the cloud voice. Through the real store
// and the real analysis of real Azure audio (`Fixture.audio`, two sentences, 80 characters).

private let chapterZero = ChapterKey(bookID: TestBook.id, chapterIndex: 0)

/// A cold start at 1x at sentence 0 with a first request size of 80: the first piece is
/// exactly the fixture's two sentences.
private func coldStart(_ harness: SchedulerHarness) async {
    await harness.start([Configs.withFirstRequestSize(80, Configs.a)])
    await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
    await harness.advance(by: 0.6)
}

/// A 200 whose whole body arrived (no error; HTTP/2, so the transport saw it end) and whose
/// audio is `audio`: the owner's five answers of 80,928 bytes were such answers.
private func wholeBody(_ audio: Data) -> [SynthesisEvent] {
    [.responseStarted(ResponseHead(status: 200, contentType: "audio/mpeg"))]
        + stride(from: 0, to: audio.count, by: 20_000).map { .bytes(audio.subdata(in: $0..<min($0 + 20_000, audio.count))) }
        + [.finished(SynthesisCompletion(
            report: AttemptReport(requestStarted: true, bodyFullySent: true, httpStatus: 200, bytesReceived: audio.count),
            networkProtocol: .h2, timing: Responses.timing(0, 0.5)))]
}

/// `CutSentences.record`, for `#expect` (which takes no mutating call).
private func recordCut(
    _ cuts: inout CutSentences, _ index: Int, in chapter: ChapterKey, sentences: [TTSSentence], fingerprint: VoiceFingerprint
) -> Bool {
    cuts.record(index, in: chapter, sentences: sentences, fingerprint: fingerprint)
}

@Suite struct CutSentencesTests {
    private let chapter = ChapterKey(bookID: "book", chapterIndex: 3)
    private let fingerprint = Configs.azureA.fingerprint

    private func sentences(_ texts: [String]) -> [TTSSentence] {
        var offset = 0
        return texts.map { part in
            defer { offset += max(part.utf16.count, 1) }
            return TTSSentence(sentence: Sentence(range: offset..<offset + max(part.utf16.count, 1), paragraphIndex: 0), ttsText: part)
        }
    }

    /// The first cut verdict leaves the sentence to the next piece; the second leaves it to
    /// the next voice.
    @Test func aSentenceIsHandedOnAtItsSecondCutVerdict() {
        var cuts = CutSentences()
        let chapterSentences = sentences(["一句。", "二句。", "三句。"])
        #expect(!recordCut(&cuts, 1, in: chapter, sentences: chapterSentences, fingerprint: fingerprint))
        #expect(cuts.verdicts(on: 1, in: chapter, ttsText: "二句。", fingerprint: fingerprint) == 1)
        #expect(cuts.verdicts(on: 2, in: chapter, ttsText: "三句。", fingerprint: fingerprint) == 0)
        #expect(!recordCut(&cuts, 2, in: chapter, sentences: chapterSentences, fingerprint: fingerprint))
        #expect(recordCut(&cuts, 1, in: chapter, sentences: chapterSentences, fingerprint: fingerprint))
        #expect(recordCut(&cuts, 2, in: chapter, sentences: chapterSentences, fingerprint: fingerprint))
    }

    /// A verdict is about the sentence the audio stops confirming in: the first spoken one
    /// after the kept part. The sentences after it (which the audio may never have reached)
    /// get none (review finding voice-code-1: a whole tail of a 1,000-character piece was
    /// handed on to the on-device voice after two cuts in its first sentence).
    @Test func theVerdictIsOnTheSentenceAfterTheKeptPart() {
        let chapterSentences = sentences(["一句。", "二句。", "", "四句。", "五句。"])
        // Nothing kept: the piece's first sentence.
        #expect(CutSentences.cutSentence(in: 1..<5, keptEnd: nil, sentences: chapterSentences) == 1)
        // Sentence 1 kept: the next spoken one, past the skipped sentence 2.
        #expect(CutSentences.cutSentence(in: 1..<5, keptEnd: 2, sentences: chapterSentences) == 3)
        #expect(CutSentences.cutSentence(in: 1..<5, keptEnd: 4, sentences: chapterSentences) == 4)
        // Everything kept, or nothing spoken left: no verdict.
        #expect(CutSentences.cutSentence(in: 1..<5, keptEnd: 5, sentences: chapterSentences) == nil)
        #expect(CutSentences.cutSentence(in: 2..<3, keptEnd: nil, sentences: chapterSentences) == nil)
        // A kept end outside the piece is clamped to it.
        #expect(CutSentences.cutSentence(in: 1..<5, keptEnd: 0, sentences: chapterSentences) == 1)
        #expect(CutSentences.cutSentence(in: 3..<9, keptEnd: nil, sentences: chapterSentences) == 3)
    }

    /// "The same sentence": the same chapter, index, text and voice settings (the speed is
    /// one of them). Sentences with no audio are not counted.
    @Test func anotherTextVoiceOrSpeedStartsOver() {
        var cuts = CutSentences()
        let before = sentences(["一句。", "二句。"])
        let after = sentences(["一句。", "改过的二句。"])
        let faster = Configs.atRate(1.25, Configs.azureA).fingerprint
        #expect(!recordCut(&cuts, 1, in: chapter, sentences: before, fingerprint: fingerprint))
        #expect(!recordCut(&cuts, 1, in: chapter, sentences: after, fingerprint: fingerprint))
        #expect(!recordCut(&cuts, 1, in: chapter, sentences: before, fingerprint: faster))
        #expect(!recordCut(&cuts, 1, in: chapter, sentences: before, fingerprint: Configs.azureB.fingerprint))
        let other = ChapterKey(bookID: "book", chapterIndex: 4)
        #expect(!recordCut(&cuts, 1, in: other, sentences: before, fingerprint: fingerprint))
        let skipped = sentences(["一句。", ""])
        #expect(!recordCut(&cuts, 1, in: chapter, sentences: skipped, fingerprint: fingerprint))
        #expect(!recordCut(&cuts, 1, in: chapter, sentences: skipped, fingerprint: fingerprint))
        // Out of range: nothing.
        #expect(!recordCut(&cuts, 5, in: chapter, sentences: before, fingerprint: fingerprint))
        // The original pair is at its second verdict now.
        #expect(recordCut(&cuts, 1, in: chapter, sentences: before, fingerprint: fingerprint))
    }

    @Test func aTextChangeOrAForgottenBookForgetsTheVerdicts() {
        var cuts = CutSentences()
        let chapterSentences = sentences(["一句。", "二句。"])
        let elsewhere = ChapterKey(bookID: "other", chapterIndex: 0)
        _ = cuts.record(1, in: chapter, sentences: chapterSentences, fingerprint: fingerprint)
        _ = cuts.record(1, in: elsewhere, sentences: chapterSentences, fingerprint: fingerprint)
        cuts.forgetBook("book")
        #expect(cuts.verdicts(on: 1, in: chapter, ttsText: "二句。", fingerprint: fingerprint) == 0)
        #expect(cuts.verdicts(on: 1, in: elsewhere, ttsText: "二句。", fingerprint: fingerprint) == 1)
        cuts.forgetBook(nil)
        #expect(cuts.verdicts(on: 1, in: elsewhere, ttsText: "二句。", fingerprint: fingerprint) == 0)
    }
}

@Suite struct CutAudioInAWholeBodyTests {
    /// A whole answer whose audio stops mid-sentence: what the audio confirms is kept, the
    /// characters count as bought, the link is not degraded, no gap opens, and the sentence
    /// after the kept one goes into the next piece of normal size at once. The log line
    /// says why it was judged cut.
    @Test func aCutAnswerIsNotALinkLoss() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await coldStart(harness)
        #expect(await harness.piece(of: 0)?.range == 0..<2)
        // 14 s of the 16.2 s answer: past the pause after the first sentence, in the second.
        await harness.answer(0, with: wholeBody(Fixture.audio.prefix(14 * 6000)))

        let settled = try #require(harness.requestDiagnostics().first)
        #expect(settled.outcome == .cutAudio)
        #expect(settled.receivedCounted == settled.reservedCounted && settled.lostCounted == 0)
        let cut = try #require(settled.audioCut)
        #expect(cut.neededSilenceMilliseconds == 400)
        #expect(try #require(cut.closingSilenceMilliseconds) < cut.neededSilenceMilliseconds)
        #expect(abs(try #require(cut.audioMilliseconds) - 14_000) <= 48)
        #expect(!cut.endUndecodable)
        let audio = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        guard case .stored = audio.source(forSentence: 0) else {
            Issue.record("the first sentence was not kept")
            return
        }
        guard case .missing = audio.source(forSentence: 1) else {
            Issue.record("the second sentence is not a hole")
            return
        }
        #expect(await harness.link().configs.first?.state == .healthy)

        // No gap: the next piece goes as soon as playback wants it, from sentence 1, at the
        // size a healthy link gets (not rule 3's 80 or what the audio delivered).
        // (After the seek's first piece the debouncer paces the next, about 4.3 s.)
        await harness.listen(.playing, at: 0, stayed: 5, played: 7)
        await harness.advance(by: 5)
        try #require(harness.requests.count == 2)
        let next = try #require(await harness.piece(of: 1))
        #expect(next.range.lowerBound == 1)
        #expect(next.range.count > 1)
        #expect(harness.requests[1].request.text.count > 80)
        // Rule 4's first gap would have held it 15 s after the loss.
        #expect(harness.requests[1].at - harness.requests[0].at < 10)
    }

    /// The drive of 2026-12-02, replayed: the same sentence comes back cut in a whole answer
    /// twice. No gap, never `degraded`; at the second verdict that sentence is left to the
    /// on-device voice and the cloud voice goes on with the next one; the sentence is bought
    /// twice in all, and nothing is booked as lost.
    @Test func theSameSentenceCutTwiceIsReadOnDevice() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await coldStart(harness)
        let sentences = try await harness.sentences()
        let hole = sentences[1].ttsText
        // First verdict: the tail of the first piece (as the 997-character piece at 10:02).
        await harness.answer(0, with: wholeBody(Fixture.audio.prefix(14 * 6000)))
        await harness.listen(.playing, at: 0, stayed: 5, played: 7)
        await harness.advance(by: 5)
        try #require(harness.requests.count == 2)
        #expect(try #require(await harness.piece(of: 1)).range.lowerBound == 1)
        #expect(harness.requests[1].request.text.hasPrefix(hole))

        // Second verdict: the answer starting with that sentence stops before its end, so
        // the audio confirms nothing.
        await harness.answer(1, with: wholeBody(Fixture.audio.prefix(6 * 6000)))
        let audio = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        #expect(audio.localOnly.contains { $0.contains(1) })
        guard case .localOnly = audio.source(forSentence: 1) else {
            Issue.record("the sentence cut twice is not for the on-device voice")
            return
        }
        // The on-device voice reads it as the playhead reaches it; the cloud voice goes on
        // with the next sentence.
        let reading = LocalVoicePlayhead(
            sentence: SentencePosition(chapterIndex: 0, sentenceIndex: 1), remainingSeconds: 6, secondsPerCharacter: 0.2)
        await harness.listen(.localVoice(reading), at: 1, stayed: 5)
        await harness.advance(by: 5)
        try #require(harness.requests.count >= 3)
        let resumed = try #require(await harness.piece(of: 2))
        #expect(resumed.range.lowerBound == 2)
        await harness.answer(2, with: Responses.whole(SchedulerHarness.audio(for: harness.requests[2].request)))
        let after = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        guard case .stored = after.source(forSentence: 2) else {
            Issue.record("the cloud voice does not go on with the next sentence")
            return
        }

        // The sentence was bought twice, and never again.
        let sim = ListeningSimulation(harness: harness)
        await sim.run(for: 60)
        #expect(harness.requests.count { $0.request.text.contains(hole) } == 2)
        // No gap, never degraded, nothing lost.
        let settled = harness.requestDiagnostics()
        #expect(settled.prefix(2).map(\.outcome) == [.cutAudio, .cutAudio])
        #expect(settled.allSatisfy { $0.lostCounted == 0 })
        #expect(await harness.link().configs.first?.state == .healthy)
        let gaps = zip(harness.requests, harness.requests.dropFirst()).prefix(2).map { $1.at - $0.at }
        #expect(gaps.allSatisfy { $0 < 10 })
    }
}

extension CutAudioInAWholeBodyTests {
    /// Review finding voice-code-1: a cut in the middle of a larger piece, then a second cut
    /// in the same sentence. Only that sentence goes to the on-device voice; the sentences
    /// after it in the first piece, which neither answer reached, stay holes for the cloud
    /// voice, and its next piece starts right after the sentence handed on.
    @Test func aCutInsideAPieceHandsOnOnlyTheSentenceItStopsIn() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start([Configs.withFirstRequestSize(200, Configs.a)])
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 0.6)
        let first = try #require(await harness.piece(of: 0)).range
        #expect(first.lowerBound == 0 && first.count > 3)
        // 14 s of the fixture: past the pause after its first sentence, in its second.
        await harness.answer(0, with: wholeBody(Fixture.audio.prefix(14 * 6000)))
        await harness.listen(.playing, at: 0, stayed: 5, played: 7)
        await harness.advance(by: 5)
        try #require(harness.requests.count == 2)
        let second = try #require(await harness.piece(of: 1)).range
        #expect(second.lowerBound == 1 && second.upperBound >= first.upperBound)
        // 6 s: inside sentence 1 again; nothing is confirmed.
        await harness.answer(1, with: wholeBody(Fixture.audio.prefix(6 * 6000)))
        let audio = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        #expect(audio.localOnly == [1..<2])
        for sentence in 2..<first.upperBound {
            guard case .missing = audio.source(forSentence: sentence) else {
                Issue.record("sentence \(sentence) is not a plain hole")
                return
            }
        }
        // The on-device voice reads sentence 1; the cloud voice goes on from sentence 2.
        let reading = LocalVoicePlayhead(
            sentence: SentencePosition(chapterIndex: 0, sentenceIndex: 1), remainingSeconds: 6, secondsPerCharacter: 0.2)
        await harness.listen(.localVoice(reading), at: 1, stayed: 5)
        await harness.advance(by: 5)
        try #require(harness.requests.count >= 3)
        #expect(try #require(await harness.piece(of: 2)).range.lowerBound == 2)
    }
}

@Suite struct SpentLinkMemoryRelaunchTests {
    /// Build 13 launched `degraded` from the memory the 10:02 loss had saved 7 hours before
    /// (level 0, a ceiling of 498 for 10 minutes). Through the real store and launch: a
    /// spent memory starts nothing; one with something left still starts `degraded`.
    @Test(arguments: [(level: 0, ceiling: 498 as Int?, savedSecondsAgo: 7.0 * 3600, degraded: false),
                      (level: 2, ceiling: nil, savedSecondsAgo: 7.0 * 3600, degraded: true),
                      (level: 0, ceiling: 498, savedSecondsAgo: 120, degraded: true)])
    func aRelaunchStartsDegradedOnlyFromWhatIsLeft(level: Int, ceiling: Int?, savedSecondsAgo: TimeInterval, degraded: Bool) async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        let host = try #require(Configs.azureA.host as String?)
        try harness.database.linkMemory.saveLinkMemory(SavedLinkMemory(
            savedAt: harness.dates.now().addingTimeInterval(-savedSecondsAgo),
            links: [LinkMemory(host: host, lossLevel: level, ceiling: ceiling, ceilingSecondsLeft: ceiling == nil ? 0 : 600)]))
        await harness.start([Configs.withFirstRequestSize(80, Configs.a)])
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 0.6)
        #expect(await harness.link().configs.first?.state == (degraded ? .degraded : .healthy))
    }
}
