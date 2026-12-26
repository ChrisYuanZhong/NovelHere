#if os(iOS)
import AVFAudio
import CallKit
import UIKit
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

    private typealias Operation = LifecycleDiagnostic.SessionOperation

    private static func configuration(_ session: AVAudioSession) -> Operation.Configuration {
        .init(category: session.category.rawValue, mode: session.mode.rawValue, options: session.categoryOptions.rawValue,
              otherPlaying: session.isOtherAudioPlaying, primaryPlaying: session.secondaryAudioShouldBeSilencedHint)
    }

    public func activate(mixesWithOthers: Bool, diagnostics: any DiagnosticsSink) async throws(AudioSessionError) {
        let state = await UIApplication.shared.applicationState.rawValue
        let session = AVAudioSession.sharedInstance()
        let options: AVAudioSession.CategoryOptions = mixesWithOthers ? .mixWithOthers : []
        let before = Self.configuration(session)
        var stage = Operation.Stage.category
        var failure: NSError?
        var code: Int?
        defer {
            var entry = LifecycleDiagnostic(.sessionOperation, code: code, mixes: mixesWithOthers)
            entry.sessionOperation = .init(stage: stage, before: before, after: Self.configuration(session),
                                           applicationState: state, error: failure)
            diagnostics.record(.lifecycle(entry))
        }
        do {
            if session.category != .playback || session.mode != .spokenAudio || session.routeSharingPolicy != .default
                || session.categoryOptions != options {
                try session.setCategory(.playback, mode: .spokenAudio, policy: .default, options: options)
            }
            stage = .activate
            if #available(iOS 27, *), !ProcessInfo.processInfo.isiOSAppOnMac {
                guard try await session.activate(options: []) else { throw AudioSessionError.activationFailed(code: 0) }
            } else {
                try session.setActive(true)
            }
        } catch let error as AudioSessionError {
            code = 0
            throw error
        } catch {
            failure = error as NSError
            code = (error as NSError).code
            throw .activationFailed(code: (error as NSError).code)
        }
    }

    public func restoreExclusiveConfiguration(diagnostics: any DiagnosticsSink) async {
        let state = await UIApplication.shared.applicationState.rawValue
        let session = AVAudioSession.sharedInstance()
        guard session.category == .playback, session.mode == .spokenAudio,
              session.categoryOptions.contains(.mixWithOthers) else { return }
        let before = Self.configuration(session)
        var failure: NSError?
        do {
            try session.setCategory(.playback, mode: .spokenAudio, policy: .default, options: [])
        } catch {
            failure = error as NSError
        }
        var entry = LifecycleDiagnostic(.sessionOperation, code: failure?.code, mixes: false)
        entry.sessionOperation = .init(stage: .category, before: before, after: Self.configuration(session),
                                       applicationState: state, error: failure)
        diagnostics.record(.lifecycle(entry))
    }

    public func deactivate(diagnostics: any DiagnosticsSink) async {
        let state = await UIApplication.shared.applicationState.rawValue
        let session = AVAudioSession.sharedInstance()
        let before = Self.configuration(session)
        var failure: NSError?
        var code: Int?
        do {
            if #available(iOS 27, *), !ProcessInfo.processInfo.isiOSAppOnMac {
                if try await !session.deactivate(options: .notifyOthersOnDeactivation) { code = 0 }
            } else {
                try session.setActive(false, options: .notifyOthersOnDeactivation)
            }
        } catch {
            failure = error as NSError
            code = (error as NSError).code
        }
        var entry = LifecycleDiagnostic(.sessionOperation, code: code)
        entry.sessionOperation = .init(stage: .deactivate, before: before, after: Self.configuration(session),
                                       applicationState: state, error: failure)
        diagnostics.record(.lifecycle(entry))
    }

    public func route() async -> AudioRoute {
        Self.route(of: AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType))
    }

    @MainActor private static let calls = CXCallObserver()

    /// Prompt style is a system hint, not a Siri identifier. Avoid speaking
    /// over microphone use, short-prompt requests, and ringing or ongoing calls.
    @MainActor public func shouldDeferSpeech() async -> Bool {
        AVAudioSession.sharedInstance().promptStyle != .normal || Self.calls.calls.contains { !$0.hasEnded }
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
