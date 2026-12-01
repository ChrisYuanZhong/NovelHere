import Foundation
import ListeningCoordinator
import MediaPlayer
import OSLog

/// What a command's event carried: the rate of a rate change, the phase of a fast-forward
/// or rewind.
enum RemoteCommandPayload: Sendable, Equatable {
    case none
    case rate(Double)
    case seek(RemoteSeekPhase)
}

/// The parts of `MPRemoteCommandCenter` HereBook uses, so tests can fire handlers without
/// the system's center.
@MainActor
protocol RemoteCommandCenter: AnyObject {
    /// Registers the one handler of a command; called once per command, never removed.
    func addHandler(for kind: RemoteCommandKind, _ handler: @escaping @Sendable (RemoteCommandPayload) -> Void)
    func setEnabled(_ isEnabled: Bool, for kind: RemoteCommandKind)
    func setSupportedRates(_ rates: [Double])
    /// Turns the skip commands (±N s) off and clears their intervals (decision 59), so the
    /// system shows previous / next track instead.
    func disableSkipCommands()
}

/// `MPRemoteCommandCenter` as `RemoteCommandConfiguring` (PLAN 6.9): one handler per command,
/// registered when this is made at app start and never removed (PLAN 7), each command
/// handed to the sink as `SystemEvent.remoteCommand`. `configure` only changes what is
/// enabled and the rates offered.
///
/// The skip commands are turned off for good (decision 59): while they are on, the lock
/// screen, Control Center, CarPlay and the Dynamic Island draw ±N s in place of ⏮ ⏭.
/// Handlers return at once; the command runs when the app forwards the event to the facade.
/// DEBUG builds log every command received (category `RemoteCommands`).
@MainActor
public final class SystemRemoteCommands: RemoteCommandConfiguring {
    private let center: any RemoteCommandCenter

    public convenience init(sink: @escaping @Sendable (SystemEvent) -> Void) {
        self.init(center: SystemRemoteCommandCenter(), sink: sink)
    }

    init(center: any RemoteCommandCenter, sink: @escaping @Sendable (SystemEvent) -> Void) {
        self.center = center
        center.disableSkipCommands()
        for kind in RemoteCommandKind.allCases {
            center.addHandler(for: kind, Self.handler(kind, sink: sink))
        }
        apply(RemoteCommandConfiguration())
    }

    public func configure(_ configuration: RemoteCommandConfiguration) async {
        apply(configuration)
    }

    private func apply(_ configuration: RemoteCommandConfiguration) {
        for kind in RemoteCommandKind.allCases {
            center.setEnabled(configuration.enabled.contains(kind), for: kind)
        }
        center.setSupportedRates(configuration.supportedRates)
    }

    /// Nonisolated, so the handler is too.
    private nonisolated static func handler(
        _ kind: RemoteCommandKind, sink: @escaping @Sendable (SystemEvent) -> Void
    ) -> @Sendable (RemoteCommandPayload) -> Void {
        { payload in
            #if DEBUG
                logger.debug("Remote command: \(kind.rawValue, privacy: .public) \(String(describing: payload), privacy: .public)")
            #endif
            if let command = command(kind, payload: payload) { sink(.remoteCommand(command)) }
        }
    }

    /// The coordinator's command for a fired one; nil for a rate change that carried no
    /// rate. A fast-forward or rewind without its phase counts as its end: one step.
    nonisolated static func command(_ kind: RemoteCommandKind, payload: RemoteCommandPayload) -> RemoteCommand? {
        let phase = if case .seek(let phase) = payload { phase } else { RemoteSeekPhase.ended }
        switch kind {
        case .play: return .play
        case .pause: return .pause
        case .togglePlayPause: return .togglePlayPause
        case .stop: return .stop
        case .nextTrack: return .nextTrack
        case .previousTrack: return .previousTrack
        case .seekForward: return .seekForward(phase)
        case .seekBackward: return .seekBackward(phase)
        case .changePlaybackRate:
            guard case .rate(let rate) = payload else { return nil }
            return .changePlaybackRate(rate)
        }
    }

    #if DEBUG
        private nonisolated static let logger = Logger(subsystem: "com.chrisyuanzhong.HereBook", category: "RemoteCommands")
    #endif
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

    func setSupportedRates(_ rates: [Double]) {
        center.changePlaybackRateCommand.supportedPlaybackRates = rates.map { NSNumber(value: $0) }
    }

    func disableSkipCommands() {
        for skip in [center.skipForwardCommand, center.skipBackwardCommand] {
            skip.isEnabled = false
            skip.preferredIntervals = []
        }
    }

    private func command(_ kind: RemoteCommandKind) -> MPRemoteCommand {
        switch kind {
        case .play: center.playCommand
        case .pause: center.pauseCommand
        case .togglePlayPause: center.togglePlayPauseCommand
        case .stop: center.stopCommand
        case .nextTrack: center.nextTrackCommand
        case .previousTrack: center.previousTrackCommand
        case .seekForward: center.seekForwardCommand
        case .seekBackward: center.seekBackwardCommand
        case .changePlaybackRate: center.changePlaybackRateCommand
        }
    }

    /// Nonisolated, so MediaPlayer may call the target on any thread.
    private nonisolated static func target(_ handler: @escaping @Sendable (RemoteCommandPayload) -> Void)
        -> (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus
    {
        { event in
            switch event {
            case let change as MPChangePlaybackRateCommandEvent: handler(.rate(Double(change.playbackRate)))
            case let seek as MPSeekCommandEvent: handler(.seek(seek.type == .beginSeeking ? .began : .ended))
            default: handler(.none)
            }
            return .success
        }
    }
}
