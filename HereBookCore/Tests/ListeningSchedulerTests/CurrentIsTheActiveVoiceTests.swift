import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSConfig
import TTSControl
import TTSPlanning
@testable import ListeningScheduler

// requests-6 §3.2: Current is the active config's voice at its speed. Another configured
// voice's stored audio is Current only in the ranges handed on to it (PLAN 6.7: what every
// voice before it gave nothing usable for); elsewhere it is the Short-term Buffer, and the
// current voice is bought there.

private let chapterZero = ChapterKey(bookID: TestBook.id, chapterIndex: 0)

@Suite struct CurrentIsTheActiveVoiceTests {
    /// Requests-6 decision 52: every voice switch is answered by a `.link` stamped with it,
    /// also when the config chosen stays the one in use (the top config, chosen again), so
    /// the coordinator decides the switch on the scheduler's answer, not on a timer.
    @Test func everyVoiceSwitchIsAnsweredByAStatusStampedWithIt() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start([Configs.a, Configs.b])
        await harness.listen(.paused, at: 0)
        let before = await harness.scheduler.lastLink
        #expect(before.activeConfigID == "a" && before.voiceSwitch == 0)
        await harness.scheduler.update(ListeningDemand(
            bookID: TestBook.id, playhead: SentencePosition(chapterIndex: 0, sentenceIndex: 0), activity: .paused,
            seekGeneration: 1, voice: .primaryCloud, voiceSwitch: 1))
        await harness.settle()
        let answer = await harness.scheduler.lastLink
        #expect(answer.activeConfigID == "a")
        #expect(answer.voiceSwitch == 1, "published although the config chosen is the same")
    }

    /// Yunxi (`b`) stored audio ahead while the listener had chosen it; back on Xiaoxiao
    /// (`a`), Yunxi's audio is the buffer and Xiaoxiao is bought there.
    @Test func anotherVoicesAudioIsTheBufferAndTheActiveVoiceBuysThere() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start([Configs.a, Configs.b])
        var first = 0
        await harness.listen(.playing, at: 0, stayed: 30, voice: .nextCloud)
        let answered = await harness.answerDownloads(from: &first, until: harness.clock.now() + 30, quiet: 5)
        var yunxi: Set<Int> = []
        for index in answered where harness.piecesByRequest[index]?.chapter == 0 { yunxi.formUnion(harness.piecesByRequest[index]!.range) }
        try #require(yunxi.contains(1))

        let before = harness.requests.count
        first = before
        await harness.listen(.playing, at: 0, stayed: 30, voice: .primaryCloud)
        await harness.answerDownloads(from: &first, until: harness.clock.now() + 30, quiet: 5)
        #expect(await harness.link().activeConfigID == "a")
        let audio = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        #expect(audio.voices.map(\.configID) == ["a", "b"])
        #expect(audio.voices[1].servesOnly == [], "nothing was handed on to b")
        let buffer = audio.fallbacks.first { $0.origin == .buffer && $0.fingerprint.voice == Configs.azureB.voice }
        #expect(buffer?.coverage.isCovered(1) == true)
        var xiaoxiao: Set<Int> = []
        for (index, piece) in harness.piecesByRequest where index >= before && piece.chapter == 0 { xiaoxiao.formUnion(piece.range) }
        #expect(!xiaoxiao.isDisjoint(with: yunxi), "the active voice is bought where Yunxi's audio is")
        #expect(harness.requests.dropFirst(before).allSatisfy { harness.configID(forHost: $0.request.session.host) == "a" })
    }

    /// The pure rule: a lower voice serves the ranges handed on to it, and its coverage is
    /// never an exclusion of the first voice.
    @Test func aHandedOnRangeOfALowerVoiceIsStillCurrent() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        let sentences = try await harness.sentences()
        let first = Configs.azureA.fingerprint
        let second = Configs.azureB.fingerprint
        func coverage(_ voice: VoiceFingerprint) -> CoverageMap {
            CoverageMap(chapterIndex: 0, fingerprint: voice, sentences: sentences, pieces: [])
        }
        let view = ChapterView(
            chapter: chapterZero, sentences: sentences,
            voices: [
                ChapterView.Voice(configID: "a", fingerprint: first, coverage: coverage(first), excluded: RangeSet(4..<8)),
                ChapterView.Voice(configID: "b", fingerprint: second, coverage: coverage(second), excluded: RangeSet(6..<7)),
            ])
        #expect(view.servesOnly(forVoiceAt: 0) == nil)
        #expect(view.servesOnly(forVoiceAt: 1) == [4..<6, 7..<8])
        #expect(view.excluded(forVoiceAt: 0) == RangeSet(4..<8))
        #expect(view.handedOn(toVoiceAt: 1) == RangeSet(4..<6).union(RangeSet(7..<8)))
    }

    /// A range a voice is not asked for again in this process (a piece error twice) is
    /// read by the on-device voice: it is never handed on to a lower voice (owner,
    /// 2026-12-08). A range the voice above handed on is left to the on-device voice by
    /// the lower voice the same way.
    @Test func aRangeLeftToTheOnDeviceVoiceIsNotHandedOn() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        let sentences = try await harness.sentences()
        let first = Configs.azureA.fingerprint
        let second = Configs.azureB.fingerprint
        func coverage(_ voice: VoiceFingerprint) -> CoverageMap {
            CoverageMap(chapterIndex: 0, fingerprint: voice, sentences: sentences, pieces: [])
        }
        let view = ChapterView(
            chapter: chapterZero, sentences: sentences,
            voices: [
                ChapterView.Voice(
                    configID: "a", fingerprint: first, coverage: coverage(first), excluded: RangeSet(4..<6),
                    onDeviceOnly: RangeSet(0..<2)),
                ChapterView.Voice(
                    configID: "b", fingerprint: second, coverage: coverage(second), excluded: RangeSet(),
                    onDeviceOnly: RangeSet(5..<6)),
            ])
        #expect(view.excluded(forVoiceAt: 0) == RangeSet(0..<2).union(RangeSet(4..<6)))
        #expect(view.handedOn(toVoiceAt: 1) == RangeSet(4..<5))
        #expect(view.localOnly == RangeSet(0..<2).union(RangeSet(5..<6)))
    }
}
