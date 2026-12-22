import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
@testable import ListeningCoordinator

/// What the screens hear before a play's command is done, and once its audio is late: the
/// play button's Pause from the tap on (`NowPlayingSnapshot.isPlayStarting`), and the word
/// of a wait only after a while (`isWaitWorded`). And the session after a sample.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PlayStartingTests {
    private static let refused = AudioSessionError.activationFailed(code: 561_015_905)

    /// Never listened to, open with stored audio, and a play given that waits for the session.
    private func startingPlay(_ harness: Harness) async throws -> CommandTask<PlayStart> {
        await harness.store(chapter: 0, [0..<3, 3..<6])
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        harness.session.hold()
        let play = CommandTask { try await harness.coordinator.play() }
        await harness.waitUntil { harness.session.heldCount == 1 }
        return play
    }

    @Test func aPlayIsToldFromTheTapAndNothingElseChanges() async throws {
        let harness = Harness()
        let play = try await startingPlay(harness)
        let snapshot = harness.coordinator.snapshot
        #expect(snapshot.isPlayStarting)
        #expect(snapshot.state == .paused)
        #expect(snapshot.chapterWait == nil)
        #expect(!snapshot.isPlayWaiting)
        // The Lock Screen hears nothing before the audio starts.
        #expect(harness.nowPlaying.infos.isEmpty)

        harness.session.release()
        _ = try await play.value(harness)
        await harness.waitUntil { !harness.coordinator.snapshot.isPlayStarting }
        #expect(!harness.coordinator.snapshot.isPlayStarting)
        #expect(harness.coordinator.snapshot.state == .loading)
    }

    /// The app's Pause and the lock screen's: the button turns back at once, no audio
    /// starts, and a book never listened to gets no listening position.
    @Test(arguments: [false, true]) func aPauseBeforeTheAudioEndsThePlay(isRemote: Bool) async throws {
        let harness = Harness()
        let play = try await startingPlay(harness)
        harness.renderer.clearCalls()
        let pause = Task {
            if isRemote {
                await harness.coordinator.handle(.remoteCommand(.pause))
            } else {
                await harness.coordinator.pause()
            }
        }
        await harness.waitUntil { harness.coordinator.pausesGiven == 1 }
        #expect(!harness.coordinator.snapshot.isPlayStarting)

        harness.session.release()
        await pause.value
        await #expect(throws: PlaybackError.gaveWay) { try await play.value(harness) }
        await harness.settle()
        #expect(!harness.renderer.calls.contains(.play))
        #expect(harness.positions.saves.isEmpty)
        let snapshot = harness.coordinator.snapshot
        #expect(snapshot.state == .paused)
        #expect(snapshot.lastError == nil)
        #expect(!snapshot.isPlayStarting)
        #expect(harness.coordinator.pausesGiven == 0)

        // The next play plays.
        _ = try await harness.coordinator.play()
        #expect(harness.renderer.calls.contains(.play))
        #expect(harness.coordinator.snapshot.state == .loading)
    }

    @Test func aPlayThatFailsTurnsTheButtonBack() async throws {
        let harness = Harness()
        let play = try await startingPlay(harness)
        harness.session.fail(with: .activationFailed(code: 1))
        harness.session.release()
        await #expect(throws: PlaybackError.sessionActivationFailed(code: 1)) { try await play.value(harness) }
        await harness.waitUntil { !harness.coordinator.snapshot.isPlayStarting }
        #expect(!harness.coordinator.snapshot.isPlayStarting)
        #expect(harness.coordinator.snapshot.lastError == .sessionActivationFailed(code: 1))
    }

    /// A play the system refuses is still a play while it is tried again, from the app or
    /// the lock screen, until it plays, a Pause ends it, or the retries give up.
    @Test(arguments: [false, true]) func aRefusedPlayIsStartingWhileItIsTriedAgain(isRemote: Bool) async throws {
        let harness = try await CoordinatorLifecycleTests.playing()
        await harness.coordinator.pause()
        harness.session.fail(with: Self.refused)
        let play = CommandTask {
            if isRemote {
                await harness.coordinator.handle(.remoteCommand(.play))
            } else {
                _ = try await harness.coordinator.play()
            }
        }
        await harness.waitUntil { harness.coordinator.activationRetry != nil }
        await harness.settle()
        #expect(harness.coordinator.snapshot.isPlayStarting)
        await harness.advance(to: 100.5)
        #expect(harness.coordinator.snapshot.isPlayStarting)
        #expect(harness.coordinator.snapshot.state == .paused)

        await harness.coordinator.pause()
        _ = try await play.value(harness)
        #expect(!harness.coordinator.snapshot.isPlayStarting)
        #expect(harness.coordinator.activationRetry == nil)
        #expect(harness.coordinator.snapshot.lastError == nil)

        let again = CommandTask { try await harness.coordinator.play() }
        await harness.waitUntil { harness.coordinator.activationRetry != nil }
        await harness.settle()
        #expect(harness.coordinator.snapshot.isPlayStarting)
        await harness.advance(to: 101)
        await harness.advance(to: 102)
        await #expect(throws: PlaybackError.self) { try await again.value(harness) }
        #expect(!harness.coordinator.snapshot.isPlayStarting)
    }

    /// A Pause given while a retry waits for the session ends it with no audio and no error.
    @Test func aPauseDuringARetrysActivationEndsIt() async throws {
        let harness = try await CoordinatorLifecycleTests.playing()
        await harness.coordinator.pause()
        harness.session.fail(with: Self.refused)
        let play = CommandTask { try await harness.coordinator.play() }
        await harness.waitUntil { harness.coordinator.activationRetry != nil }
        await harness.settle()
        harness.session.fail(with: nil)
        harness.session.hold()
        harness.renderer.clearCalls()
        let retry = Task { await harness.advance(to: 100.5) }
        await harness.waitUntil { harness.session.heldCount == 1 }
        let pause = Task { await harness.coordinator.pause() }
        await harness.waitUntil { harness.coordinator.pausesGiven == 1 }
        harness.session.release()
        await pause.value
        await retry.value
        _ = try await play.value(harness)
        #expect(!harness.renderer.calls.contains(.play))
        #expect(harness.coordinator.activationRetry == nil)
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(harness.coordinator.snapshot.lastError == nil)
        #expect(!harness.coordinator.snapshot.isPlayStarting)
    }

    // MARK: - The word of a wait

    @Test func aWaitIsWordedOnlyOnceItLastsAndNoLongerOnceAudioStarts() async throws {
        let harness = Harness()
        harness.coordinator.waitWordShownAfter = .milliseconds(30)
        await harness.store(chapter: 0, [0..<3, 3..<6])
        await harness.start()
        _ = try await harness.openAndPlay()
        // The state is told at once, the word not.
        #expect(harness.coordinator.snapshot.state == .loading)
        #expect(!harness.coordinator.snapshot.isWaitWorded)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(10)
        while !harness.coordinator.snapshot.isWaitWorded, clock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
        #expect(harness.coordinator.snapshot.isWaitWorded)
        #expect(harness.coordinator.snapshot.state == .loading)

        await harness.play(item: 0)
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(!harness.coordinator.snapshot.isWaitWorded)
    }

    @Test func audioThatComesBeforeTheWordLeavesNone() async throws {
        let harness = Harness()
        harness.coordinator.waitWordShownAfter = .milliseconds(100)
        await harness.store(chapter: 0, [0..<3, 3..<6])
        await harness.start()
        let every = harness.coordinator.everySnapshot()
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        try await Task.sleep(for: .milliseconds(200))
        await harness.coordinator.pause()
        for await snapshot in every {
            #expect(!snapshot.isWaitWorded)
            if snapshot.state == .paused, snapshot.hasListeningPosition { break }
        }
    }

    // MARK: - The session after a sample

    @Test func aSampleReleasesTheSessionOnlyWhileNoBookHoldsIt() async throws {
        let harness = Harness()
        await harness.store(chapter: 0, [0..<3, 3..<6])
        await harness.start()
        await harness.coordinator.releaseSessionAfterSample()
        #expect(harness.session.deactivations == 1)
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .bookStart)
        await harness.coordinator.releaseSessionAfterSample()
        #expect(harness.session.deactivations == 2)

        _ = try await harness.coordinator.play()
        await harness.play(item: 0)
        await harness.coordinator.releaseSessionAfterSample()
        await harness.coordinator.pause()
        await harness.coordinator.releaseSessionAfterSample()
        #expect(harness.session.deactivations == 2)
        // Past the window, the session is still the paused book's.
        await harness.advance(by: 30)
        #expect(harness.coordinator.lifecycle.phase == .pausedCold)
        await harness.coordinator.releaseSessionAfterSample()
        #expect(harness.session.deactivations == 2)
    }

    /// Given while a play starts, it waits for its turn and finds the book playing.
    @Test func aSampleThatEndsAsAPlayStartsLeavesTheSession() async throws {
        let harness = Harness()
        let play = try await startingPlay(harness)
        let release = Task { await harness.coordinator.releaseSessionAfterSample() }
        for _ in 0..<50 { await Task.yield() }
        harness.session.release()
        _ = try await play.value(harness)
        await release.value
        #expect(harness.session.deactivations == 0)
        #expect(harness.coordinator.lifecycle.phase == .playing)
    }
}
