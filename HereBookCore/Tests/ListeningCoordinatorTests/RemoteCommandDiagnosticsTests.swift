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

    @Test func everyCommandIsLoggedWithWhichItIs() async throws {
        let harness = await SeekTests.harness()
        try await harness.coordinator.open(bookID: Fixture.bookID)
        await harness.coordinator.handle(.remoteCommand(.nextTrack))
        await harness.coordinator.handle(.remoteCommand(.previousTrack))
        await harness.coordinator.handle(.remoteCommand(.skipForward(seconds: 30)))
        await harness.coordinator.handle(.remoteCommand(.skipBackward(seconds: 15)))
        #expect(remoteEntries(harness) == [
            LifecycleDiagnostic(.remoteCommand, code: 5),
            LifecycleDiagnostic(.remoteCommand, code: 6),
            LifecycleDiagnostic(.remoteCommand, code: 7, seconds: 30),
            LifecycleDiagnostic(.remoteCommand, code: 8, seconds: 15),
        ])
    }

    @Test func aCommandThatFailsIsLoggedAsFailed() async {
        let harness = await SeekTests.harness()
        await harness.coordinator.handle(.remoteCommand(.nextTrack))
        #expect(remoteEntries(harness) == [
            LifecycleDiagnostic(.remoteCommand, code: 5), LifecycleDiagnostic(.remoteCommandFailed, code: 5),
        ])
    }

    @Test func theCodesAreFixedAndDistinct() {
        let commands: [RemoteCommand] = [
            .play, .pause, .togglePlayPause, .stop, .nextTrack, .previousTrack, .skipForward(seconds: 15),
            .skipBackward(seconds: 15), .changePlaybackRate(1),
        ]
        #expect(commands.map(\.diagnosticCode) == Array(1...9))
    }
}
