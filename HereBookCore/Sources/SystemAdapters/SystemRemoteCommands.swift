import Foundation
import ListeningCoordinator
import MediaPlayer
import Synchronization

/// What a command's event carried: the interval of a skip, the rate of a rate change.
enum RemoteCommandPayload: Sendable, Equatable {
    case none
    case interval(Double)
    case rate(Double)
}

/// The parts of `MPRemoteCommandCenter` HereBook uses, so tests can fire handlers without
/// the system's center.
@MainActor
protocol RemoteCommandCenter: AnyObject {
    /// Registers the one handler of a command; called once per command, never removed.
    func addHandler(for kind: RemoteCommandKind, _ handler: @escaping @Sendable (RemoteCommandPayload) -> Void)
    func setEnabled(_ isEnabled: Bool, for kind: RemoteCommandKind)
    func setSkipIntervals(_ seconds: Double)
    func setSupportedRates(_ rates: [Double])
}

/// `MPRemoteCommandCenter` as `RemoteCommandConfiguring` (PLAN 6.9): one handler per command,
/// registered when this is made at app start and never removed (PLAN 7), each command
/// handed to the sink as `SystemEvent.remoteCommand`. `configure` only changes what is
/// enabled, the skip interval shown and the rates offered.
///
/// A skip without an interval in its event skips by the configured interval. Handlers
/// return at once; the command runs when the app forwards the event to the facade.
@MainActor
public final class SystemRemoteCommands: RemoteCommandConfiguring {
    private let center: any RemoteCommandCenter
    private let skipInterval: SkipInterval

    public convenience init(sink: @escaping @Sendable (SystemEvent) -> Void) {
        self.init(center: SystemRemoteCommandCenter(), sink: sink)
    }

    init(center: any RemoteCommandCenter, sink: @escaping @Sendable (SystemEvent) -> Void) {
        self.center = center
        let defaults = RemoteCommandConfiguration()
        let interval = SkipInterval(defaults.skipIntervalSeconds)
        skipInterval = interval
        for kind in RemoteCommandKind.allCases {
            center.addHandler(for: kind, Self.handler(kind, skipInterval: interval, sink: sink))
        }
        apply(defaults)
    }

    public func configure(_ configuration: RemoteCommandConfiguration) async {
        apply(configuration)
    }

    private func apply(_ configuration: RemoteCommandConfiguration) {
        skipInterval.seconds = configuration.skipIntervalSeconds
        for kind in RemoteCommandKind.allCases {
            center.setEnabled(configuration.enabled.contains(kind), for: kind)
        }
        center.setSkipIntervals(configuration.skipIntervalSeconds)
        center.setSupportedRates(configuration.supportedRates)
    }

    /// Nonisolated, so the handler is too.
    private nonisolated static func handler(
        _ kind: RemoteCommandKind, skipInterval: SkipInterval, sink: @escaping @Sendable (SystemEvent) -> Void
    ) -> @Sendable (RemoteCommandPayload) -> Void {
        { payload in
            let command = command(kind, payload: payload, skipInterval: skipInterval.seconds)
            if let command { sink(.remoteCommand(command)) }
        }
    }

    /// The coordinator's command for a fired one; nil for a rate change that carried no rate.
    nonisolated static func command(_ kind: RemoteCommandKind, payload: RemoteCommandPayload, skipInterval: Double)
        -> RemoteCommand?
    {
        let seconds = if case .interval(let seconds) = payload, seconds > 0 { seconds } else { skipInterval }
        switch kind {
        case .play: return .play
        case .pause: return .pause
        case .togglePlayPause: return .togglePlayPause
        case .stop: return .stop
        case .nextTrack: return .nextTrack
        case .previousTrack: return .previousTrack
        case .skipForward: return .skipForward(seconds: seconds)
        case .skipBackward: return .skipBackward(seconds: seconds)
        case .changePlaybackRate:
            guard case .rate(let rate) = payload else { return nil }
            return .changePlaybackRate(rate)
        }
    }
}

/// The configured skip interval, read by the handlers, which MediaPlayer may call off the
/// main thread.
final class SkipInterval: Sendable {
    private let value: Mutex<Double>

    init(_ seconds: Double) {
        value = Mutex(seconds)
    }

    var seconds: Double {
        get { value.withLock { $0 } }
        set { value.withLock { $0 = newValue } }
    }
}

/// The system's `MPRemoteCommandCenter`.
@MainActor
final class SystemRemoteCommandCenter: RemoteCommandCenter {
    private let center = MPRemoteCommandCenter.shared()

    func addHandler(for kind: RemoteCommandKind, _ handler: @escaping @Sendable (RemoteCommandPayload) -> Void) {
        command(kind).addTarget(handler: Self.target(handler))
    }

    func setEnabled(_ isEnabled: Bool, for kind: RemoteCommandKind) {
        command(kind).isEnabled = isEnabled
    }

    func setSkipIntervals(_ seconds: Double) {
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: seconds)]
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: seconds)]
    }

    func setSupportedRates(_ rates: [Double]) {
        center.changePlaybackRateCommand.supportedPlaybackRates = rates.map { NSNumber(value: $0) }
    }

    private func command(_ kind: RemoteCommandKind) -> MPRemoteCommand {
        switch kind {
        case .play: center.playCommand
        case .pause: center.pauseCommand
        case .togglePlayPause: center.togglePlayPauseCommand
        case .stop: center.stopCommand
        case .nextTrack: center.nextTrackCommand
        case .previousTrack: center.previousTrackCommand
        case .skipForward: center.skipForwardCommand
        case .skipBackward: center.skipBackwardCommand
        case .changePlaybackRate: center.changePlaybackRateCommand
        }
    }

    /// Nonisolated, so MediaPlayer may call the target on any thread.
    private nonisolated static func target(_ handler: @escaping @Sendable (RemoteCommandPayload) -> Void)
        -> (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus
    {
        { event in
            switch event {
            case let skip as MPSkipIntervalCommandEvent: handler(.interval(skip.interval))
            case let change as MPChangePlaybackRateCommandEvent: handler(.rate(Double(change.playbackRate)))
            default: handler(.none)
            }
            return .success
        }
    }
}
