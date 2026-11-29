import AVFAudio
import CoreModel
import Foundation
import ListeningContracts

/// The `LocalVoiceProvider` of PLAN 6.8 on the voices the system has installed:
/// `AVSpeechSynthesisVoice.speechVoices()` for the list, `AVSpeechSynthesizer.write` for
/// the audio.
///
/// Created by the app; called by `Listening` (the fallback voice) and by the settings
/// screen (list, preview). A voice is only ever taken by identifier. The utterance keeps
/// the voice's default rate: speed is the renderer's time-pitch, as for cloud audio.
public struct SystemVoiceProvider: LocalVoiceProvider {
    private let watchdog: Duration

    /// - Parameter watchdogSeconds: how long a voice may deliver nothing before the render
    ///   ends with `LocalVoiceError.producedNoAudio`. A voice's first buffer took up to
    ///   0.7 s on a Mac (docs/spikes/on-device-voice.md). A text with nothing to say would
    ///   get no callback at all; it never reaches a voice (`nothingToSay`).
    public init(watchdogSeconds: TimeInterval = 5) {
        watchdog = .seconds(max(watchdogSeconds, 0))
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
        let writer = SystemSpeechWriter(text: text, voice: voice)
        return try await SpeechRenderSession(writer: writer).run(watchdog: watchdog)
    }
}
