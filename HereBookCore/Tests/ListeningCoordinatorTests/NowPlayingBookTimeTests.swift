import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// Now Playing and the player's chapter clock in book time (design-2 §1.7, owner question
/// 11): the times are seconds of audio at 1x, the rate is the real speed of the audio heard,
/// so the system's extrapolation (elapsed + time x rate) keeps step with the audio.
@MainActor @Suite struct NowPlayingBookTimeTests {
    static func start(_ entry: Int) -> TimeInterval { 0.13 + Double(entry) * 2 }

    /// The chapter's two pieces made at `fingerprint`'s speed, playing at 1.13 s into the
    /// first, with the listening speed `rate`.
    static func playing(rate: Double, fingerprint: VoiceFingerprint) async throws -> Harness {
        let harness = Harness(preferences: ListeningPreferences(speeds: .all(rate)))
        let chapter = await harness.chapter(0)
        let records = [0..<3, 3..<6].map { Fixture.piece(chapter, sentences: $0, fingerprint: fingerprint) }
        for record in records { harness.pieces.add(record) }
        harness.setAudio(Fixture.audio(chapter, stored: records, fingerprint: fingerprint))
        await harness.start(link: LinkStatus(
            activeConfigID: Fixture.configID, activeVoice: fingerprint, state: .healthy, outlook: .expected))
        _ = try await harness.openAndPlay()
        await harness.play(item: 0, atSeconds: 1.13)
        return harness
    }

    /// Listening seconds of the chapter as its stored audio says.
    static func storedSeconds(_ harness: Harness) async -> TimeInterval {
        let chapter = await harness.chapter(0)
        let audio = harness.coordinator.book?.audio[0]
        return chapter.sentences.indices.reduce(0) { $0 + (audio?.voices.first?.coverage.duration(ofSentence: $1) ?? 0) }
    }

    @Test func audioMadeAt1_5IsPublishedInBookTimeWithTheRealRate() async throws {
        let harness = try await Self.playing(rate: 1.5, fingerprint: Fixture.fastVoice)
        let real = await Self.storedSeconds(harness)
        #expect(real > 10)
        let info = try #require(harness.nowPlaying.infos.last)
        #expect(info.rate == 1.5)
        // 1.0 s heard of sentence 0 (from its start at 0.13 s) is 1.5 s of book time.
        #expect(abs(info.elapsedSeconds - 1.5) < 1e-9)
        #expect(abs((info.durationSeconds ?? 0) - real * 1.5) < 1e-9)
        let snapshot = harness.coordinator.snapshot
        #expect(snapshot.rate == 1.5)
        #expect(snapshot.audibleSpeed == 1.5)
        #expect(abs(snapshot.chapterElapsedSeconds - 1.5) < 1e-9)
        #expect(abs((snapshot.chapterDurationSeconds ?? 0) - real * 1.5) < 1e-9)
    }

    @Test func audioMadeAt1xPlaysAtItsOwnRateWhateverTheSetting() async throws {
        // The old audio of a bridge (design-2 §1.4): made at 1x, heard at 1x.
        let harness = try await Self.playing(rate: 1.5, fingerprint: Fixture.voice)
        let info = try #require(harness.nowPlaying.infos.last)
        #expect(info.rate == 1)
        #expect(abs(info.elapsedSeconds - 1) < 1e-9)
        #expect(harness.coordinator.snapshot.rate == 1.5)
        // The player's clock moves on as the lock screen's does: at the audio's speed, not
        // the setting's.
        #expect(harness.coordinator.snapshot.audibleSpeed == 1)
    }

    @Test func textNotStoredIsEstimatedAt1xInBookTime() async throws {
        // Only the first piece is stored: the other three sentences are estimated at the
        // default pace at the speed, which in book time is the default pace at 1x.
        let harness = Harness(preferences: ListeningPreferences(speeds: .all(1.5)))
        let chapter = await harness.chapter(0)
        let record = Fixture.piece(chapter, sentences: 0..<3, fingerprint: Fixture.fastVoice)
        harness.pieces.add(record)
        harness.setAudio(Fixture.audio(chapter, stored: [record], fingerprint: Fixture.fastVoice))
        await harness.start(link: LinkStatus(
            activeConfigID: Fixture.configID, activeVoice: Fixture.fastVoice, state: .healthy, outlook: .expected))
        _ = try await harness.openAndPlay()
        await harness.play(item: 0, atSeconds: 1.13)
        let unstored = chapter.sentences[3...].reduce(0) { $0 + Double($1.characterCount) } * BufferPolicy.defaultSecondsPerCharacter
        let audio = harness.coordinator.book?.audio[0]
        let stored = (0..<3).reduce(0) { $0 + (audio?.voices.first?.coverage.duration(ofSentence: $1) ?? 0) }
        let info = try #require(harness.nowPlaying.infos.last)
        #expect(abs((info.durationSeconds ?? 0) - (stored * 1.5 + unstored)) < 1e-6)
    }

    @Test func pausedPublishesRateZero() async throws {
        let harness = try await Self.playing(rate: 1.5, fingerprint: Fixture.fastVoice)
        await harness.coordinator.pause()
        await harness.settle()
        #expect(harness.nowPlaying.infos.last?.rate == 0)
        #expect(harness.nowPlaying.infos.last?.state == .paused)
    }

    @Test func theSiriStatusCountsListeningSecondsAtTheSpeed() async throws {
        let harness = try await Self.playing(rate: 1.5, fingerprint: Fixture.fastVoice)
        let real = await Self.storedSeconds(harness)
        let progress = try #require(await harness.coordinator.listeningProgress())
        // The stored listening seconds, 1 s heard: not divided by the speed again.
        #expect(abs(progress.chapterSecondsLeft - (real - 1)) < 1e-9)
    }

    /// The chapter's listening times as the sentences' durations summed one by one, the way
    /// playback reads them (`sentences(speakingTitle:)`): stored audio, else characters at
    /// the default pace.
    static func summed(_ harness: Harness, speakingTitles: Bool) async -> (before: [TimeInterval], total: TimeInterval) {
        let chapter = await harness.chapter(0)
        let audio = harness.coordinator.book?.audio[0]
        let pace = harness.coordinator.defaultPace
        var before: [TimeInterval] = []
        var total: TimeInterval = 0
        for (index, sentence) in chapter.sentences(speakingTitle: speakingTitles).enumerated() {
            before.append(total)
            guard !sentence.isSkipped else { continue }
            total += audio?.voices.lazy.compactMap { $0.coverage.duration(ofSentence: index) }.first
                ?? Double(sentence.characterCount) * pace
        }
        return (before, total)
    }

    /// The timeline is made once per chapter text, audio and settings, and the times read
    /// from it are those of the sentences summed: with titles spoken or not, stored or not.
    @Test(arguments: [true, false])
    func theChapterTimesAreTheSentencesSummedAndMadeOnce(speakingTitles: Bool) async throws {
        let harness = Harness(
            chapters: [Fixture.chapter(0, title: true, paragraphs: [3, 3])],
            preferences: ListeningPreferences(speaksChapterTitles: speakingTitles))
        let chapter = await harness.chapter(0)
        #expect(!chapter.titleSentences.isEmpty)
        let record = Fixture.piece(chapter, sentences: 1..<4)
        harness.pieces.add(record)
        harness.setAudio(Fixture.audio(chapter, stored: [record]))
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .chapter(0))
        await harness.settle()

        let made = try #require(harness.coordinator.book?.timeline)
        var expected = await Self.summed(harness, speakingTitles: speakingTitles)
        #expect(abs((harness.coordinator.chapterTiming().duration ?? 0) - expected.total) < 1e-9)
        for index in chapter.sentences.indices {
            harness.coordinator.playhead = harness.sentence(0, index)
            #expect(abs(harness.coordinator.chapterTiming().elapsed - expected.before[index]) < 1e-9)
            let skipped = chapter.sentences(speakingTitle: speakingTitles)[index].isSkipped
            #expect((harness.coordinator.sentenceDuration(at: harness.sentence(0, index)) == 0) == skipped)
        }
        #expect(harness.coordinator.book?.timeline === made, "read, not made again")

        // New audio: made again, with it.
        let more = Fixture.piece(chapter, sentences: 4..<7)
        harness.pieces.add(more)
        await harness.publish(Fixture.audio(chapter, stored: [record, more], revision: 2))
        expected = await Self.summed(harness, speakingTitles: speakingTitles)
        #expect(harness.coordinator.book?.timeline !== made)
        #expect(abs((harness.coordinator.chapterTiming().duration ?? 0) - expected.total) < 1e-9)
    }
}
