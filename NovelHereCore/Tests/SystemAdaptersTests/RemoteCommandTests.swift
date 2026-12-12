import Foundation
import ListeningContracts
import ListeningCoordinator
import Testing
@testable import SystemAdapters

/// The remote commands (PLAN 6.9): one handler per command registered at once and kept, each
/// firing handed on as a `SystemEvent`, and the configuration applied to the center.
@MainActor @Suite struct RemoteCommandTests {
    /// Decision 59: previous / next track and fast-forward / rewind are on, and the skip
    /// commands are off with no interval, so the lock screen, Control Center, CarPlay and the
    /// Dynamic Island show ⏮ ⏭ instead of ±15.
    @Test func everyCommandHasAHandlerFromTheStartAndTheSkipCommandsAreOff() {
        let center = FakeCommandCenter()
        _ = SystemRemoteCommands(center: center, sink: EventRecorder().record)
        #expect(Set(center.handlers.keys) == Set(RemoteCommandKind.allCases))
        #expect(center.enabled == Set(RemoteCommandKind.allCases))
        #expect(center.enabled.isSuperset(of: [.nextTrack, .previousTrack, .seekForward, .seekBackward]))
        #expect(center.skipCommandsDisabled)
        #expect(center.rates == RemoteCommandConfiguration().supportedRates)
    }

    /// The lock screen's speed list (design-2 §1.2): the quarter steps of 0.5x to 2x, every
    /// one a point of the speed grid, so a pick from it buys no audio of its own.
    @Test func theLockScreenOffersHalfToTwiceInQuarterSteps() {
        let rates = RemoteCommandConfiguration().supportedRates
        #expect(rates == [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2])
        #expect(rates.allSatisfy { PlaybackRate.normalized($0) == $0 && PlaybackRate.range.contains($0) })
    }

    @Test func firedCommandsBecomeRemoteCommandEvents() {
        let center = FakeCommandCenter()
        let events = EventRecorder()
        let commands = SystemRemoteCommands(center: center, sink: events.record)
        center.fire(.play)
        center.fire(.pause)
        center.fire(.togglePlayPause)
        center.fire(.stop)
        center.fire(.nextTrack)
        center.fire(.previousTrack)
        center.fire(.changePlaybackRate, .rate(1.5))
        #expect(events.recorded == [
            .remoteCommand(.play), .remoteCommand(.pause), .remoteCommand(.togglePlayPause), .remoteCommand(.stop),
            .remoteCommand(.nextTrack), .remoteCommand(.previousTrack), .remoteCommand(.changePlaybackRate(1.5)),
        ])
        _ = commands
    }

    /// A car's fast-forward and rewind (decision 59): the begin and the end of each press or
    /// hold are handed on as they come; the coordinator steps at the end.
    @Test func seeksCarryTheirPhase() {
        let center = FakeCommandCenter()
        let events = EventRecorder()
        let commands = SystemRemoteCommands(center: center, sink: events.record)
        center.fire(.seekForward, .seek(.began))
        center.fire(.seekForward, .seek(.ended))
        center.fire(.seekBackward, .seek(.began))
        center.fire(.seekBackward, .seek(.ended))
        #expect(events.recorded == [
            .remoteCommand(.seekForward(.began)), .remoteCommand(.seekForward(.ended)),
            .remoteCommand(.seekBackward(.began)), .remoteCommand(.seekBackward(.ended)),
        ])
        _ = commands
    }

    /// A seek that carries no phase counts as its end (one step); a rate change without a
    /// rate is dropped.
    @Test func missingPayloadsFallBackOrAreDropped() {
        let center = FakeCommandCenter()
        let events = EventRecorder()
        let commands = SystemRemoteCommands(center: center, sink: events.record)
        center.fire(.seekForward)
        center.fire(.seekBackward)
        center.fire(.changePlaybackRate)
        #expect(events.recorded == [.remoteCommand(.seekForward(.ended)), .remoteCommand(.seekBackward(.ended))])
        _ = commands
    }

    /// `configure` changes what is enabled and the rates offered, and never the handlers
    /// (PLAN 7: they stay registered through a pause); the skip commands stay off.
    @Test func configureChangesWhatIsShownAndKeepsTheHandlers() async {
        let center = FakeCommandCenter()
        let commands = SystemRemoteCommands(center: center, sink: EventRecorder().record)
        await commands.configure(RemoteCommandConfiguration(enabled: [.play, .pause, .togglePlayPause], supportedRates: [1, 2]))
        #expect(center.enabled == [.play, .pause, .togglePlayPause])
        #expect(center.rates == [1, 2])
        #expect(center.registrations == RemoteCommandKind.allCases.count)
        #expect(center.skipCommandsDisabled)
    }
}

/// Records what `SystemRemoteCommands` sets and fires its handlers.
@MainActor
final class FakeCommandCenter: RemoteCommandCenter {
    private(set) var handlers: [RemoteCommandKind: @Sendable (RemoteCommandPayload) -> Void] = [:]
    private(set) var registrations = 0
    private(set) var enabled: Set<RemoteCommandKind> = []
    private(set) var skipCommandsDisabled = false
    private(set) var rates: [Double] = []

    func addHandler(for kind: RemoteCommandKind, _ handler: @escaping @Sendable (RemoteCommandPayload) -> Void) {
        handlers[kind] = handler
        registrations += 1
    }

    func setEnabled(_ isEnabled: Bool, for kind: RemoteCommandKind) {
        if isEnabled { enabled.insert(kind) } else { enabled.remove(kind) }
    }

    func disableSkipCommands() {
        skipCommandsDisabled = true
    }

    func setSupportedRates(_ rates: [Double]) {
        self.rates = rates
    }

    func fire(_ kind: RemoteCommandKind, _ payload: RemoteCommandPayload = .none) {
        handlers[kind]?(payload)
    }
}
