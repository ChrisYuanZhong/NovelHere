import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// The fake lyric (decision 75): the sentence read aloud, or where play resumes, goes to
/// the players (the snapshot) and to Now Playing on one line, and Now Playing is published
/// again at each sentence.
@MainActor @Suite struct NowPlayingSentenceTests {
    /// Sentence starts of the default fixture piece: 0.13 s, then every 2 s.
    static func start(_ entry: Int) -> TimeInterval { 0.13 + Double(entry) * 2 }

    @Test func theSentenceFollowsTheVoiceInTheSnapshotAndNowPlaying() async throws {
        let harness = Harness()
        _ = await harness.store(chapter: 0, [0..<3, 3..<6])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        #expect(harness.coordinator.snapshot.sentenceText == Fixture.sentence(0, 0))
        #expect(harness.nowPlaying.infos.last?.sentence == Fixture.sentence(0, 0))
        #expect(harness.nowPlaying.infos.last?.chapterTitle == "Chapter 0")
        let published = harness.nowPlaying.infos.count

        let item = harness.queue[0].id
        harness.renderer.setPosition(RenderPosition(item: item, sample: CanonicalAudio.sampleCount(forSeconds: Self.start(1) + 0.02)))
        await harness.advance(to: 100 + Self.start(1))
        #expect(harness.highlighted == harness.sentence(0, 1))
        #expect(harness.coordinator.snapshot.sentenceText == Fixture.sentence(0, 1))
        let info = try #require(harness.nowPlaying.infos.last)
        #expect(info.sentence == Fixture.sentence(0, 1))
        #expect(harness.nowPlaying.infos.count == published + 1)
        // Published with the time read at the boundary: 0.02 s into sentence 1.
        #expect(abs(info.elapsedSeconds - (Self.start(1) + 0.02 - Self.start(0))) < 1e-6)
    }

    @Test func pausedTheSentenceIsWherePlayResumes() async throws {
        let harness = Harness()
        _ = await harness.store(chapter: 0, [0..<3, 3..<6])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        await harness.coordinator.pause()
        await harness.settle()
        #expect(harness.coordinator.snapshot.sentenceText == Fixture.sentence(0, 0))
        #expect(harness.nowPlaying.infos.last?.sentence == Fixture.sentence(0, 0))
    }

    /// Show Sentence as Lyrics off: Now Playing is given no sentence (it shows the book and
    /// its author) and is not published again at each sentence; turned on, the sentence
    /// comes at once.
    @Test func turnedOffNowPlayingHasNoSentenceAndKeepsStill() async throws {
        let harness = Harness(preferences: ListeningPreferences(showsSentenceLyrics: false))
        _ = await harness.store(chapter: 0, [0..<3, 3..<6])
        await harness.start()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        #expect(harness.nowPlaying.infos.last?.sentence == nil)
        #expect(harness.nowPlaying.infos.last?.author == "作者")
        let published = harness.nowPlaying.infos.count

        let item = harness.queue[0].id
        harness.renderer.setPosition(RenderPosition(item: item, sample: CanonicalAudio.sampleCount(forSeconds: Self.start(1) + 0.02)))
        await harness.advance(to: 100 + Self.start(1))
        #expect(harness.highlighted == harness.sentence(0, 1))
        #expect(harness.nowPlaying.infos.count == published)

        await harness.coordinator.apply(ListeningPreferences(showsSentenceLyrics: true))
        await harness.settle()
        #expect(harness.nowPlaying.infos.last?.sentence == Fixture.sentence(0, 1))
        #expect(harness.nowPlaying.infos.count == published + 1)
    }

    @Test func aLineHasItsWhiteSpaceFolded() {
        #expect(NowPlayingLine.make("　　他说：\n“走吧。”  ") == "他说： “走吧。”")
        #expect(NowPlayingLine.make("One.\n\nTwo.") == "One. Two.")
        #expect(NowPlayingLine.make(" \n　") == nil)
        #expect(NowPlayingLine.make(nil) == nil)
    }
}
