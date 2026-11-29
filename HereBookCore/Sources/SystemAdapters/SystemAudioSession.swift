#if os(iOS)
import AVFAudio
import ListeningCoordinator

/// The shared `AVAudioSession` as `AudioSessionControlling` (PLAN 6.9: category `.playback`,
/// mode `.spokenAudio`, background mode `audio` in Info.plist).
///
/// `activate` sets the category when it is not set already and then always asks for
/// activation: the system may have deactivated the session since (an interruption), and
/// asking an active session again changes nothing. Both calls use iOS 27's asynchronous
/// activation, so no thread blocks on the audio server. `deactivate` lets an interrupted
/// app resume (`notifyOthersOnDeactivation`); the coordinator calls it only on an explicit
/// stop and on closing the book (PLAN 7).
public struct SystemAudioSession: AudioSessionControlling {
    public init() {}

    public func activate() async throws(AudioSessionError) {
        let session = AVAudioSession.sharedInstance()
        do {
            if session.category != .playback || session.mode != .spokenAudio {
                try session.setCategory(.playback, mode: .spokenAudio)
            }
            guard try await session.activate(options: []) else { throw AudioSessionError.activationFailed(code: 0) }
        } catch let error as AudioSessionError {
            throw error
        } catch {
            throw .activationFailed(code: (error as NSError).code)
        }
    }

    public func deactivate() async {
        _ = try? await AVAudioSession.sharedInstance().deactivate(options: .notifyOthersOnDeactivation)
    }
}
#endif
