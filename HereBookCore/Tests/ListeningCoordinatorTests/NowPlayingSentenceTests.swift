import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// The fake lyric (decision 75): the sentence read aloud, or where play resumes, goes to
/// the players (the snapshot) and to Now Playing on one line, and Now Playing is published
/// again at each sentence, and at each line of a long one.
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

    /// A sentence too long for one line: Now Playing and the compact header show it a line
    /// at a time, each line from its share of the sentence's characters in its audio (2 s
    /// here), woken by the boundary timer; the large player keeps the whole sentence.
    @Test func aLongSentenceIsShownALineAtATime() async throws {
        let long = "春天来了，河边的柳树发出新芽，孩子们在田野里奔跑，老人们坐在门口晒太阳。"
        // 18 Chinese characters to a line, the default.
        let lines = ["春天来了，河边的柳树发出新芽，", "孩子们在田野里奔跑，老人们坐在门口晒", "太阳。"]
        #expect(LyricLines.split(long) == lines)
        let chapter = ChapterContent(
            title: "Chapter 0", text: long + Fixture.sentence(0, 1) + Fixture.sentence(0, 2), styleRuns: [])
        let harness = Harness(chapters: [chapter])
        _ = await harness.store(chapter: 0, [0..<3])
        await harness.start()
        _ = try await harness.openAndPlay()
        let started = harness.clock.now()
        await harness.play(item: 0)
        #expect(harness.nowPlaying.infos.last?.sentence == lines[0])
        #expect(harness.coordinator.snapshot.sentenceLine == lines[0])
        #expect(harness.coordinator.snapshot.sentenceText == long)
        let published = harness.nowPlaying.infos.count
        // The second line starts 15 of the 36 characters in: 0.83 s.
        #expect(try abs(#require(harness.coordinator.boundaryDeadline) - (started + 2.0 * 15 / 36)) < 1e-6)

        let item = harness.queue[0].id
        harness.renderer.setPosition(RenderPosition(item: item, sample: CanonicalAudio.sampleCount(forSeconds: Self.start(0) + 0.85)))
        await harness.advance(to: started + 0.85)
        #expect(harness.highlighted == harness.sentence(0, 0))
        #expect(harness.nowPlaying.infos.last?.sentence == lines[1])
        #expect(harness.coordinator.snapshot.sentenceLine == lines[1])
        #expect(harness.nowPlaying.infos.count == published + 1)
        // The third at 33 of 36: 1.83 s.
        #expect(try abs(#require(harness.coordinator.boundaryDeadline) - (started + 2.0 * 33 / 36)) < 1e-6)

        // A new Line Length takes effect at once: 20 characters keep the rest on one line.
        await harness.coordinator.apply(ListeningPreferences(lyricLineWidth: 20 * LyricLines.wideWidth))
        await harness.settle()
        #expect(harness.nowPlaying.infos.last?.sentence == "孩子们在田野里奔跑，老人们坐在门口晒太阳。")
        await harness.coordinator.apply(ListeningPreferences())
        await harness.settle()

        // Paused, nothing is due.
        await harness.coordinator.pause()
        await harness.settle()
        #expect(harness.coordinator.boundaryDeadline == nil)
        #expect(harness.nowPlaying.infos.last?.sentence == lines[1])
    }

    /// Show Sentence as Lyrics off: no wake for the lines of a long sentence.
    @Test func turnedOffNoLineWakes() async throws {
        let long = "春天来了，河边的柳树发出新芽，孩子们在田野里奔跑，老人们坐在门口晒太阳。"
        let chapter = ChapterContent(
            title: "Chapter 0", text: long + Fixture.sentence(0, 1) + Fixture.sentence(0, 2), styleRuns: [])
        let harness = Harness(chapters: [chapter], preferences: ListeningPreferences(showsSentenceLyrics: false))
        _ = await harness.store(chapter: 0, [0..<3])
        await harness.start()
        _ = try await harness.openAndPlay()
        let started = harness.clock.now()
        await harness.play(item: 0)
        // The next sentence's boundary, 2 s and more on, not the next line's at 0.83 s.
        #expect(try #require(harness.coordinator.boundaryDeadline) >= started + 2)
    }

    @Test func aLineHasItsWhiteSpaceFolded() {
        #expect(NowPlayingLine.make("　　他说：\n“走吧。”  ") == "他说： “走吧。”")
        #expect(NowPlayingLine.make("One.\n\nTwo.") == "One. Two.")
        #expect(NowPlayingLine.make(" \n　") == nil)
        #expect(NowPlayingLine.make(nil) == nil)
    }
}
