import Foundation
import ListeningContracts
import ListeningCoordinator
import Testing
@testable import SystemAdapters

/// The remote commands (PLAN 6.9): one handler per command registered at once and kept, each
/// firing handed on as a `SystemEvent`, and the configuration applied to the center.
@MainActor @Suite struct RemoteCommandTests {
    @Test func everyCommandHasAHandlerFromTheStart() {
        let center = FakeCommandCenter()
        _ = SystemRemoteCommands(center: center, sink: EventRecorder().record)
        #expect(Set(center.handlers.keys) == Set(RemoteCommandKind.allCases))
        #expect(center.enabled == Set(RemoteCommandKind.allCases))
        #expect(center.skipIntervals == 15)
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
        center.fire(.skipForward, .interval(30))
        center.fire(.skipBackward, .interval(10))
        center.fire(.changePlaybackRate, .rate(1.5))
        #expect(events.recorded == [
            .remoteCommand(.play), .remoteCommand(.pause), .remoteCommand(.togglePlayPause), .remoteCommand(.stop),
            .remoteCommand(.nextTrack), .remoteCommand(.previousTrack), .remoteCommand(.skipForward(seconds: 30)),
            .remoteCommand(.skipBackward(seconds: 10)), .remoteCommand(.changePlaybackRate(1.5)),
        ])
        _ = commands
    }

    /// A skip that carries no interval skips by the configured one; a rate change without a
    /// rate is dropped.
    @Test func missingPayloadsFallBackOrAreDropped() async {
        let center = FakeCommandCenter()
        let events = EventRecorder()
        let commands = SystemRemoteCommands(center: center, sink: events.record)
        center.fire(.skipForward)
        await commands.configure(RemoteCommandConfiguration(skipIntervalSeconds: 30))
        center.fire(.skipBackward)
        center.fire(.changePlaybackRate)
        #expect(events.recorded == [.remoteCommand(.skipForward(seconds: 15)), .remoteCommand(.skipBackward(seconds: 30))])
    }

    /// `configure` changes what is enabled, the interval shown and the rates offered, and
    /// never the handlers (PLAN 7: they stay registered through a pause).
    @Test func configureChangesWhatIsShownAndKeepsTheHandlers() async {
        let center = FakeCommandCenter()
        let commands = SystemRemoteCommands(center: center, sink: EventRecorder().record)
        await commands.configure(RemoteCommandConfiguration(
            enabled: [.play, .pause, .togglePlayPause], skipIntervalSeconds: 30, supportedRates: [1, 2]))
        #expect(center.enabled == [.play, .pause, .togglePlayPause])
        #expect(center.skipIntervals == 30)
        #expect(center.rates == [1, 2])
        #expect(center.registrations == RemoteCommandKind.allCases.count)
    }
}

/// Records what `SystemRemoteCommands` sets and fires its handlers.
@MainActor
final class FakeCommandCenter: RemoteCommandCenter {
    private(set) var handlers: [RemoteCommandKind: @Sendable (RemoteCommandPayload) -> Void] = [:]
    private(set) var registrations = 0
    private(set) var enabled: Set<RemoteCommandKind> = []
    private(set) var skipIntervals: Double?
    private(set) var rates: [Double] = []

    func addHandler(for kind: RemoteCommandKind, _ handler: @escaping @Sendable (RemoteCommandPayload) -> Void) {
        handlers[kind] = handler
        registrations += 1
    }

    func setEnabled(_ isEnabled: Bool, for kind: RemoteCommandKind) {
        if isEnabled { enabled.insert(kind) } else { enabled.remove(kind) }
    }

    func setSkipIntervals(_ seconds: Double) {
        skipIntervals = seconds
    }

    func setSupportedRates(_ rates: [Double]) {
        self.rates = rates
    }

    func fire(_ kind: RemoteCommandKind, _ payload: RemoteCommandPayload = .none) {
        handlers[kind]?(payload)
    }
}
