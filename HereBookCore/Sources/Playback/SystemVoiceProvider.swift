import AVFAudio
import CoreModel
import Foundation
import ListeningContracts

/// The `LocalVoiceProvider` of PLAN 6.8 on the voices the system has installed:
/// `AVSpeechSynthesisVoice.speechVoices()` for the list, `AVSpeechSynthesizer.write` for
/// the audio.
///
/// Created by the app; called by `Listening` (the fallback voice) and by the settings
/// screen (list, preview). A voice is only ever taken by identifier. The listening speed of
/// each render is the utterance's rate, from the measured `LocalSpeechRate` table
/// (design-2 §1.9), as cloud audio is synthesized at it; the renderer plays at 1x.
public struct SystemVoiceProvider: LocalVoiceProvider {
    private let watchdog: Duration

    /// - Parameter watchdogSeconds: how long a voice may deliver nothing before the render
    ///   ends with `LocalVoiceError.producedNoAudio`, counted only while the main thread
    ///   runs (it delivers there: `SpeechRenderSession`). A voice's first buffer took up to
    ///   0.7 s on a Mac (docs/spikes/on-device-voice.md). A text with nothing to say would
    ///   get no callback at all; it never reaches a voice (`nothingToSay`).
    public init(watchdogSeconds: TimeInterval = 5) {
        watchdog = .seconds(max(watchdogSeconds, 0))
    }

    public func installedVoices() async -> [LocalVoice] {
        AVSpeechSynthesisVoice.speechVoices().map(LocalVoice.init)
    }

    /// At the voice's normal speed (1x).
    public func render(_ text: String, voiceID: String) async throws -> PCMChunk {
        try await render(text, voiceID: voiceID, rate: PlaybackRate.normal)
    }

    public func render(_ text: String, voiceID: String, rate: Double) async throws -> PCMChunk {
        guard SpeakableText.hasSpeakableContent(text) else { throw LocalVoiceError.nothingToSay }
        guard let voice = AVSpeechSynthesisVoice(identifier: voiceID) else {
            throw LocalVoiceError.voiceNotInstalled
        }
        try Task.checkCancellation()
        let writer = SystemSpeechWriter(text: text, voice: voice, utteranceRate: LocalSpeechRate.utteranceRate(for: rate))
        return try await SpeechRenderSession(writer: writer).run(watchdog: watchdog)
    }

    /// The table's fastest speed, never above `PlaybackRate.range`.
    public var maximumRate: Double {
        min(LocalSpeechRate.maxMultiplier, PlaybackRate.range.upperBound)
    }
}
