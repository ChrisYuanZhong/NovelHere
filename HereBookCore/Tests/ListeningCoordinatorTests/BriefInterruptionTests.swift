import Foundation
import ListeningContracts
import Testing
@testable import ListeningCoordinator

/// Resume After Short Interruptions (requests-8 decision 60): off by default, the system's
/// recommendation decides; on, an interruption of a few seconds that ends without it (the
/// car door opening) resumes, unless the audio would play from the phone itself.
@MainActor @Suite struct BriefInterruptionTests {
    private static let headphones = AudioRoute(ports: [.bluetoothA2DP])

    private func playing(resumes: Bool, route: AudioRoute = headphones) async throws -> Harness {
        let harness = try await CoordinatorLifecycleTests.playing(
            preferences: ListeningPreferences(resumesAfterBriefInterruptions: resumes))
        harness.session.setRoute(route)
        return harness
    }

    /// The car door: interrupted while playing, ended 0.3 s later without the recommendation.
    private func briefInterruption(_ harness: Harness, lasting seconds: TimeInterval = 0.3) async {
        await harness.coordinator.handle(.interruptionBegan())
        harness.renderer.clearCalls()
        await harness.advance(by: seconds)
        await harness.coordinator.handle(.interruptionEnded(shouldResume: false))
        await harness.settle()
    }

    private func endEntry(_ harness: Harness) -> LifecycleDiagnostic? {
        harness.diagnostics.events.lazy.compactMap { event -> LifecycleDiagnostic? in
            guard case .lifecycle(let entry) = event, entry.event == .sessionInterruptionEnded else { return nil }
            return entry
        }.last
    }

    @Test func offByDefaultTheSystemDecides() async throws {
        #expect(ListeningPreferences().resumesAfterBriefInterruptions == false)
        let harness = try await playing(resumes: false)
        await briefInterruption(harness)
        #expect(!harness.renderer.calls.contains(.play))
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(endEntry(harness)?.code == 0)
    }

    @Test func onABriefInterruptionResumes() async throws {
        let harness = try await playing(resumes: true)
        await briefInterruption(harness)
        #expect(harness.renderer.calls.contains(.play))
        #expect(harness.session.activations == 2)
        #expect(harness.coordinator.snapshot.state == .playing)
        let entry = try #require(endEntry(harness))
        #expect(entry.code == 2)
        #expect(entry.route == [.bluetoothA2DP])
        #expect(abs((entry.seconds ?? 0) - 0.3) < 0.001)
    }

    @Test func onALongerInterruptionStaysPaused() async throws {
        let harness = try await playing(resumes: true)
        await briefInterruption(harness, lasting: PlaybackCoordinator.briefInterruptionSeconds + 0.5)
        #expect(!harness.renderer.calls.contains(.play))
        #expect(harness.coordinator.snapshot.state == .paused)
        #expect(endEntry(harness)?.code == 0)
    }

    @Test func neverFromThePhoneSpeaker() async throws {
        let harness = try await playing(resumes: true, route: AudioRoute(ports: [.speaker]))
        await briefInterruption(harness)
        #expect(!harness.renderer.calls.contains(.play))
        #expect(harness.coordinator.snapshot.state == .paused)
    }

    @Test func aPauseDuringItIsKept() async throws {
        let harness = try await playing(resumes: true)
        await harness.coordinator.handle(.interruptionBegan())
        await harness.coordinator.handle(.remoteCommand(.pause))
        harness.renderer.clearCalls()
        await harness.coordinator.handle(.interruptionEnded(shouldResume: false))
        await harness.settle()
        #expect(!harness.renderer.calls.contains(.play))
        #expect(harness.coordinator.snapshot.state == .paused)
    }

    /// Paused before the interruption: nothing was interrupted, nothing resumes.
    @Test func notWhenItWasNotPlaying() async throws {
        let harness = try await playing(resumes: true)
        await harness.coordinator.pause()
        await briefInterruption(harness)
        #expect(!harness.renderer.calls.contains(.play))
        #expect(harness.coordinator.snapshot.state == .paused)
    }

    @Test func theRecommendationStillResumesWithTheSettingOn() async throws {
        let harness = try await playing(resumes: true)
        await harness.coordinator.handle(.interruptionBegan())
        await harness.advance(by: 60)
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        await harness.settle()
        #expect(harness.coordinator.snapshot.state == .playing)
        #expect(endEntry(harness)?.code == 1)
    }
}
