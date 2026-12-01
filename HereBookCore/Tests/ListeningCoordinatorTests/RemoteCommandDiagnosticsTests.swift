import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
@testable import ListeningCoordinator

/// Every remote command is in the diagnostics log, with a failure after it when it could not
/// be carried out: one export tells which commands a car's buttons send and what came of
/// them (the CarPlay previous / next question).
@MainActor @Suite struct RemoteCommandDiagnosticsTests {
    private func remoteEntries(_ harness: Harness) -> [LifecycleDiagnostic] {
        harness.diagnostics.events.compactMap { event in
            guard case .lifecycle(let entry) = event,
                  entry.event == .remoteCommand || entry.event == .remoteCommandFailed else { return nil }
            return entry
        }
    }

    @Test func everyCommandIsLoggedWithWhichItIsAndTheRoute() async throws {
        let harness = await SeekTests.harness()
        harness.session.setRoute(AudioRoute(ports: [.bluetoothA2DP, .carAudio]))
        try await harness.coordinator.open(bookID: Fixture.bookID)
        await harness.coordinator.handle(.remoteCommand(.nextTrack))
        await harness.coordinator.handle(.remoteCommand(.previousTrack))
        await harness.coordinator.handle(.remoteCommand(.seekForward(.began)))
        await harness.coordinator.handle(.remoteCommand(.seekForward(.ended)))
        await harness.coordinator.handle(.remoteCommand(.seekBackward(.began)))
        await harness.coordinator.handle(.remoteCommand(.seekBackward(.ended)))
        let route: [AudioPort] = [.bluetoothA2DP, .carAudio]
        #expect(remoteEntries(harness) == [
            LifecycleDiagnostic(.remoteCommand, code: 5, route: route),
            LifecycleDiagnostic(.remoteCommand, code: 6, route: route),
            LifecycleDiagnostic(.remoteCommand, code: 10, route: route),
            LifecycleDiagnostic(.remoteCommand, code: 11, route: route),
            LifecycleDiagnostic(.remoteCommand, code: 12, route: route),
            LifecycleDiagnostic(.remoteCommand, code: 13, route: route),
        ])
    }

    @Test func aCommandThatFailsIsLoggedAsFailed() async {
        let harness = await SeekTests.harness()
        await harness.coordinator.handle(.remoteCommand(.nextTrack))
        #expect(remoteEntries(harness) == [
            LifecycleDiagnostic(.remoteCommand, code: 5, route: [.speaker]), LifecycleDiagnostic(.remoteCommandFailed, code: 5),
        ])
    }

    /// 7 and 8 were the skip commands before decision 59 and are not used again.
    @Test func theCodesAreFixedAndDistinct() {
        let commands: [RemoteCommand] = [
            .play, .pause, .togglePlayPause, .stop, .nextTrack, .previousTrack, .changePlaybackRate(1),
            .seekForward(.began), .seekForward(.ended), .seekBackward(.began), .seekBackward(.ended),
        ]
        #expect(commands.map(\.diagnosticCode) == [1, 2, 3, 4, 5, 6, 9, 10, 11, 12, 13])
    }
}
