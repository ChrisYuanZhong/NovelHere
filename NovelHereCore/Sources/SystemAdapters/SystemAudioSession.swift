#if os(iOS)
import AVFAudio
import ListeningContracts
import ListeningCoordinator

/// The shared `AVAudioSession` as `AudioSessionControlling` (PLAN 6.9: category `.playback`,
/// mode `.spokenAudio`, route sharing policy `.default`, background mode `audio` in
/// Info.plist).
///
/// The policy is the default one, which plays to the output the listener chose. Test build 9
/// tried `.longFormAudio` (decision 61): the car's physical buttons still did not reach the
/// app, the output flipped between the car and the AirPods every few seconds while CarPlay
/// was connected, and activations landed on the car's speakers. The policy is set again
/// whenever the session reports another one.
///
/// Play with Other Apps (decision 151) adds the option `.mixWithOthers` while the book plays
/// together with another app; the coordinator decides when.
///
/// `activate` sets the category when it is not set already and then always asks for
/// activation: the system may have deactivated the session since (an interruption), and
/// asking an active session again changes nothing. Both calls use iOS 27's asynchronous
/// activation, so no thread blocks on the audio server. Before iOS 27, and on a Mac (an
/// iPad app there: the asynchronous activation fails with -4 and no play starts), both use
/// `setActive`. `deactivate` lets an interrupted app resume (`notifyOthersOnDeactivation`);
/// the coordinator calls it on Stop, Close, after a sample when no book holds the session,
/// or to release a mixed session that could not safely start playback.
public struct SystemAudioSession: AudioSessionControlling {
    public init() {}

    public func activate(mixesWithOthers: Bool) async throws(AudioSessionError) {
        let session = AVAudioSession.sharedInstance()
        let options: AVAudioSession.CategoryOptions = mixesWithOthers ? .mixWithOthers : []
        do {
            if session.category != .playback || session.mode != .spokenAudio || session.routeSharingPolicy != .default
                || session.categoryOptions != options {
                try session.setCategory(.playback, mode: .spokenAudio, policy: .default, options: options)
            }
            if #available(iOS 27, *), !ProcessInfo.processInfo.isiOSAppOnMac {
                guard try await session.activate(options: []) else { throw AudioSessionError.activationFailed(code: 0) }
            } else {
                try session.setActive(true)
            }
        } catch let error as AudioSessionError {
            throw error
        } catch {
            throw .activationFailed(code: (error as NSError).code)
        }
    }

    public func deactivate() async {
        if #available(iOS 27, *), !ProcessInfo.processInfo.isiOSAppOnMac {
            _ = try? await AVAudioSession.sharedInstance().deactivate(options: .notifyOthersOnDeactivation)
        } else {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    public func route() async -> AudioRoute {
        Self.route(of: AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType))
    }

    /// The hint is true for apps whose audio does not mix; a navigation prompt and a game's
    /// ambient sound are only `isOtherAudioPlaying`.
    public func otherAudio() async -> OtherAudio {
        let session = AVAudioSession.sharedInstance()
        if session.secondaryAudioShouldBeSilencedHint { return .primary }
        return session.isOtherAudioPlaying ? .mixable : .none
    }

    /// The route of these outputs, each as its kind.
    static func route(of outputs: [AVAudioSession.Port]) -> AudioRoute {
        AudioRoute(ports: outputs.map(port))
    }

    private static func port(_ port: AVAudioSession.Port) -> AudioPort {
        switch port {
        case .builtInSpeaker: .speaker
        case .builtInReceiver: .receiver
        case .headphones: .headphones
        case .bluetoothA2DP: .bluetoothA2DP
        case .bluetoothLE: .bluetoothLE
        case .bluetoothHFP: .bluetoothHFP
        case .carAudio: .carAudio
        case .airPlay: .airPlay
        case .usbAudio: .usbAudio
        case .HDMI: .hdmi
        case .lineOut: .lineOut
        default: .other
        }
    }
}
#endif
