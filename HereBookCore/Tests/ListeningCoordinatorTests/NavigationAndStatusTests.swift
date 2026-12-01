import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// PLAN 8: `Navigate` by the step settings (跳转步长; Siri's and the buttons' each their own,
/// requests-9), `GetStatus` and `GetCurrentSentence`, and the voice the player names
/// before anything has played.
@MainActor @Suite struct NavigationAndStatusTests {
    /// Chapter 0: paragraphs of 3 and 3 sentences, chapter 1: 2 sentences; every sentence
    /// stored, 2 s each.
    static func harness(preferences: ListeningPreferences = ListeningPreferences(), link: LinkStatus? = Fixture.healthy)
        async -> Harness
    {
        let harness = Harness(
            chapters: [Fixture.chapter(0, paragraphs: [3, 3]), Fixture.chapter(1, paragraphs: [2])], preferences: preferences)
        await harness.store(chapter: 0, [0..<6])
        await harness.store(chapter: 1, [0..<2])
        await harness.start(link: link)
        return harness
    }

    func navigate(_ harness: Harness, _ action: NavigateAction, from source: StepSource = .siri) async throws {
        try await harness.coordinator.navigate(action, from: source)
        await harness.settle()
    }

    /// Siri's moves by Siri's steps; the buttons' steps are set otherwise, so a move by the
    /// wrong one shows.
    @Test func everyActionMovesAsItsNameAndTheStepsSay() async throws {
        let steps = StepSettings(
            skip: SkipStep(amount: 1, unit: .paragraph), bigSkip: SkipStep(amount: 4, unit: .sentence, kind: .bigSkip),
            siriSkip: SkipStep(amount: 2, unit: .sentence), siriBigSkip: SkipStep(amount: 1, unit: .paragraph))
        let harness = await Self.harness(preferences: ListeningPreferences(steps: steps))
        try await harness.coordinator.open(bookID: Fixture.bookID)

        try await navigate(harness, .goForward)
        #expect(harness.highlighted == harness.sentence(0, 2))
        try await navigate(harness, .goBack)
        #expect(harness.highlighted == harness.sentence(0, 0))
        try await navigate(harness, .bigStepForward)
        #expect(harness.highlighted == harness.sentence(0, 3))
        try await navigate(harness, .bigStepBack)
        #expect(harness.highlighted == harness.sentence(0, 0))
        try await navigate(harness, .nextSentence)
        #expect(harness.highlighted == harness.sentence(0, 1))
        let generation = harness.scheduler.lastDemand?.seekGeneration
        try await navigate(harness, .repeatSentence)
        #expect(harness.highlighted == harness.sentence(0, 1))
        #expect(harness.scheduler.lastDemand?.seekGeneration == generation.map { $0 + 1 })
        try await navigate(harness, .lastSentence)
        #expect(harness.highlighted == harness.sentence(0, 0))
        #expect(harness.scheduler.lastDemand?.previousSentenceRequested == true)
        try await navigate(harness, .nextParagraph)
        #expect(harness.highlighted == harness.sentence(0, 3))
        try await navigate(harness, .lastParagraph)
        #expect(harness.highlighted == harness.sentence(0, 0))
        try await navigate(harness, .nextChapter)
        #expect(harness.highlighted == harness.sentence(1, 0))
        try await navigate(harness, .lastChapter)
        #expect(harness.highlighted == harness.sentence(0, 0))
    }

    @Test func timeStepsAreListeningTime() async throws {
        let steps = StepSettings(siriSkip: SkipStep(amount: 4, unit: .second), siriBigSkip: SkipStep(amount: 1, unit: .minute))
        let harness = await Self.harness(preferences: ListeningPreferences(steps: steps))
        try await harness.coordinator.open(bookID: Fixture.bookID)
        try await navigate(harness, .goForward)
        #expect(harness.highlighted == harness.sentence(0, 2))
        // A minute reaches past the end of the book: its last sentence.
        try await navigate(harness, .bigStepForward)
        #expect(harness.highlighted == harness.sentence(1, 1))
    }

    @Test func withoutABookNavigatingFails() async {
        let harness = await Self.harness()
        await #expect(throws: PlaybackError.noBookOpen) { try await harness.coordinator.navigate(.goBack, from: .siri) }
        await #expect(throws: PlaybackError.noBookOpen) { try await harness.coordinator.navigate(.goBack, from: .buttons) }
    }

    /// requests-9: the same move from the full player's buttons and from Siri lands by each
    /// one's own step, for Go Back / Go Forward and for Jump.
    @Test func theButtonsAndSiriEachUseTheirOwnSteps() async throws {
        let steps = StepSettings(
            skip: SkipStep(amount: 1, unit: .sentence), bigSkip: SkipStep(amount: 1, unit: .paragraph, kind: .bigSkip),
            siriSkip: SkipStep(amount: 2, unit: .sentence), siriBigSkip: SkipStep(amount: 5, unit: .sentence, kind: .bigSkip))
        let harness = await Self.harness(preferences: ListeningPreferences(steps: steps))
        try await harness.coordinator.open(bookID: Fixture.bookID)

        try await navigate(harness, .goForward, from: .buttons)
        #expect(harness.highlighted == harness.sentence(0, 1))
        try await navigate(harness, .goForward, from: .siri)
        #expect(harness.highlighted == harness.sentence(0, 3))
        try await navigate(harness, .goBack, from: .buttons)
        #expect(harness.highlighted == harness.sentence(0, 2))
        try await navigate(harness, .goBack, from: .siri)
        #expect(harness.highlighted == harness.sentence(0, 0))

        try await navigate(harness, .bigStepForward, from: .buttons)
        #expect(harness.highlighted == harness.sentence(0, 3))
        try await navigate(harness, .bigStepBack, from: .buttons)
        #expect(harness.highlighted == harness.sentence(0, 0))
        try await navigate(harness, .bigStepForward, from: .siri)
        #expect(harness.highlighted == harness.sentence(0, 5))
        try await navigate(harness, .bigStepBack, from: .siri)
        #expect(harness.highlighted == harness.sentence(0, 0))

        // The fixed moves are the same from both.
        try await navigate(harness, .nextParagraph, from: .buttons)
        #expect(harness.highlighted == harness.sentence(0, 3))
        try await navigate(harness, .lastParagraph, from: .siri)
        #expect(harness.highlighted == harness.sentence(0, 0))
    }

    /// Decision 59: the remote commands do not follow the steps (no skip interval is
    /// shown), so a change of the steps configures nothing again.
    @Test func aChangeOfTheStepsConfiguresNothingAgain() async {
        let harness = await Self.harness()
        #expect(harness.remote.all == [RemoteCommandConfiguration()])
        var preferences = ListeningPreferences()
        preferences.steps.skip = SkipStep(amount: 2, unit: .minute)
        preferences.steps.bigSkip = SkipStep(amount: 10, unit: .minute)
        preferences.steps.siriSkip = SkipStep(amount: 3, unit: .sentence)
        preferences.steps.siriBigSkip = SkipStep(amount: 2, unit: .paragraph)
        await harness.coordinator.apply(preferences)
        #expect(harness.remote.all.count == 1)
    }

    @Test func theStepsOfANewSettingTakeEffect() async throws {
        let harness = await Self.harness()
        try await harness.coordinator.open(bookID: Fixture.bookID)
        var preferences = ListeningPreferences()
        preferences.steps.skip = SkipStep(amount: 1, unit: .sentence)
        preferences.steps.siriSkip = SkipStep(amount: 3, unit: .sentence)
        await harness.coordinator.apply(preferences)
        try await navigate(harness, .goForward)
        #expect(harness.highlighted == harness.sentence(0, 3))
        try await navigate(harness, .goForward, from: .buttons)
        #expect(harness.highlighted == harness.sentence(0, 4))
    }

    // MARK: - Status

    @Test func progressSaysHowFarAndHowLongIsLeft() async throws {
        let harness = await Self.harness()
        #expect(await harness.coordinator.listeningProgress() == nil)
        try await harness.coordinator.open(bookID: Fixture.bookID)
        await harness.settle()
        let start = try #require(await harness.coordinator.listeningProgress())
        let snapshot = harness.coordinator.snapshot
        let chapterLeft = try #require(snapshot.chapterDurationSeconds) - snapshot.chapterElapsedSeconds
        #expect(start.bookID == Fixture.bookID)
        #expect(start.chapterIndex == 0)
        #expect(start.bookFraction == 0)
        #expect(start.chapterSecondsLeft == chapterLeft)
        #expect(start.bookSecondsLeft > start.chapterSecondsLeft)

        // The time left is in seconds of audio, which is made at the speed: the setting
        // alone does not divide it.
        var preferences = ListeningPreferences()
        preferences.speeds = .all(2)
        await harness.coordinator.apply(preferences)
        let faster = try #require(await harness.coordinator.listeningProgress())
        #expect(abs(faster.chapterSecondsLeft - start.chapterSecondsLeft) < 1e-9)
        #expect(abs(faster.bookSecondsLeft - start.bookSecondsLeft) < 1e-9)

        // In the last chapter the book's time left is the chapter's; the fraction counts
        // the chapters before.
        try await navigate(harness, .nextChapter)
        let last = try #require(await harness.coordinator.listeningProgress())
        let first = await harness.chapter(0)
        let second = await harness.chapter(1)
        let total = first.text.utf16.count + second.text.utf16.count
        #expect(last.chapterIndex == 1)
        #expect(last.bookFraction == Double(first.text.utf16.count) / Double(total))
        #expect(last.bookSecondsLeft == last.chapterSecondsLeft)
    }

    /// Continuous playback passes over front matter, and so does the time left.
    @Test func frontMatterAheadIsNotCounted() async throws {
        let chapters = [
            Fixture.chapter(0, paragraphs: [2]), Fixture.chapter(1, paragraphs: [4], frontMatter: true),
            Fixture.chapter(2, paragraphs: [2]),
        ]
        let skipping = Harness(chapters: chapters)
        let keeping = Harness(chapters: chapters, preferences: ListeningPreferences(skipsFrontMatter: false))
        var lefts: [TimeInterval] = []
        for harness in [skipping, keeping] {
            await harness.start()
            try await harness.coordinator.open(bookID: Fixture.bookID, at: .chapter(0))
            lefts.append(try #require(await harness.coordinator.listeningProgress()).bookSecondsLeft)
        }
        let frontMatter = await skipping.chapter(1)
        let frontMatterSeconds = Double(frontMatter.text.utf16.count) * BufferPolicy.defaultSecondsPerCharacter
        #expect(abs(lefts[1] - lefts[0] - frontMatterSeconds) < 1e-9)
    }

    @Test func theCurrentSentenceIsTheHighlightedText() async throws {
        let harness = await Self.harness()
        #expect(await harness.coordinator.currentSentenceText() == nil)
        try await harness.coordinator.open(bookID: Fixture.bookID)
        #expect(await harness.coordinator.currentSentenceText() == Fixture.sentence(0, 0))
        try await navigate(harness, .nextParagraph)
        #expect(await harness.coordinator.currentSentenceText() == Fixture.sentence(0, 3))
    }

    // MARK: - The voice to come

    /// After a relaunch with no cloud audio to come (no config, no consent), the player
    /// names the on-device voice that will speak before play is pressed.
    @Test func theOnDeviceVoiceToComeIsNamedBeforeAnythingPlays() async throws {
        let harness = await Self.harness(link: LinkStatus(outlook: .unavailable(.noConfig)))
        harness.voices.setVoices([Fixture.localVoice, Fixture.betterVoice])
        try await harness.coordinator.open(bookID: Fixture.bookID)
        await harness.settle()
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.coordinator.snapshot.voice == .onDevice(voiceID: Fixture.betterVoice.id, name: Fixture.betterVoice.name))

        // The user's pick, once it changes.
        var preferences = ListeningPreferences()
        preferences.localVoiceID = Fixture.localVoice.id
        await harness.coordinator.apply(preferences)
        await harness.settle()
        #expect(harness.coordinator.snapshot.voice == .onDevice(voiceID: Fixture.localVoice.id, name: Fixture.localVoice.name))
    }

    /// While cloud audio is expected the cloud voice is named (from the link), and with no
    /// config active yet nothing is: the on-device voice is not what will play.
    @Test func whileCloudAudioIsExpectedTheOnDeviceVoiceIsNotNamed() async throws {
        let healthy = await Self.harness()
        try await healthy.coordinator.open(bookID: Fixture.bookID)
        await healthy.settle()
        #expect(healthy.coordinator.snapshot.voice == .cloud(configID: Fixture.configID, voice: Fixture.voice.voice))

        let starting = await Self.harness(link: LinkStatus(outlook: .expected))
        try await starting.coordinator.open(bookID: Fixture.bookID)
        await starting.settle()
        #expect(starting.coordinator.snapshot.voice == nil)
    }
}
