import AVFAudio
import CoreModel
import Foundation
import ListeningContracts
import Synchronization

/// The `LocalVoiceProvider` of PLAN 6.8 on the voices the system has installed:
/// `AVSpeechSynthesisVoice.speechVoices()` for the list, `AVSpeechSynthesizer.write` for
/// the audio.
///
/// Created by the app; called by `Listening` (the fallback voice) and by the settings
/// screen (list, preview). A voice is only ever taken by identifier. The listening speed is
/// the utterance's rate (`LocalSpeechSpeed`), as cloud audio is synthesized at it; the
/// renderer plays at 1x.
public struct SystemVoiceProvider: LocalVoiceProvider {
    private let watchdog: Duration
    private let speed: @Sendable () -> Double

    /// - Parameters:
    ///   - watchdogSeconds: how long a voice may deliver nothing before the render ends
    ///     with `LocalVoiceError.producedNoAudio`. A voice's first buffer took up to 0.7 s
    ///     on a Mac (docs/spikes/on-device-voice.md). A text with nothing to say would get
    ///     no callback at all; it never reaches a voice (`nothingToSay`).
    ///   - speed: the listening speed of a render, read as it begins: by default
    ///     `LocalSpeechSpeed.current`, which the facade sets. That is one value for the
    ///     whole process, so a test that measures the voice gives its own.
    public init(
        watchdogSeconds: TimeInterval = 5, speed: @escaping @Sendable () -> Double = { LocalSpeechSpeed.current.withLock { $0 } }
    ) {
        watchdog = .seconds(max(watchdogSeconds, 0))
        self.speed = speed
    }

    public func installedVoices() async -> [LocalVoice] {
        AVSpeechSynthesisVoice.speechVoices().map(LocalVoice.init)
    }

    public func render(_ text: String, voiceID: String) async throws -> PCMChunk {
        guard SpeakableText.hasSpeakableContent(text) else { throw LocalVoiceError.nothingToSay }
        guard let voice = AVSpeechSynthesisVoice(identifier: voiceID) else {
            throw LocalVoiceError.voiceNotInstalled
        }
        try Task.checkCancellation()
        let writer = SystemSpeechWriter(text: text, voice: voice, speed: speed())
        return try await SpeechRenderSession(writer: writer).run(watchdog: watchdog)
    }
}
