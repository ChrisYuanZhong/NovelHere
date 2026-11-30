import AVFAudio
import Foundation

/// What `SpeechRenderSession` needs of a synthesizer: one utterance written as buffers,
/// and a way to stop it. `SystemSpeechWriter` is the real one; tests script their own, so
/// that the watchdog, a voice that stops in the middle, Int16 delivery and cancellation
/// are tested without depending on what an installed voice happens to do.
protocol SpeechWriter: Sendable {
    /// Starts the utterance. `deliver` is called once per buffer, in order, on a thread of
    /// the writer's choosing (the system uses the main thread); a buffer without frames
    /// ends the utterance. Called once.
    func write(to deliver: @escaping AVSpeechSynthesizer.BufferCallback)

    /// Stops an utterance that is still being written. Any thread; harmless when the
    /// utterance is over or was never started.
    func stop()
}

/// One sentence on one `AVSpeechSynthesizer` of its own, at an utterance rate.
///
/// Made by `SystemVoiceProvider.render` per call, with the rate `LocalSpeechRate` gives
/// for the listening speed, and by `LocalSpeechRate.measure` with raw rates.
/// `AVSpeechSynthesizer` is not `Sendable`: it is told to write once, by the session, and
/// to stop on the main thread, where the system runs its callbacks; that is what the
/// unchecked `Sendable` stands on.
final class SystemSpeechWriter: SpeechWriter, @unchecked Sendable {
    private let synthesizer = AVSpeechSynthesizer()
    private let utterance: AVSpeechUtterance

    /// `utteranceRate` is `AVSpeechUtterance.rate` itself, clamped to the system's limits.
    init(text: String, voice: AVSpeechSynthesisVoice, utteranceRate: Float = AVSpeechUtteranceDefaultSpeechRate) {
        utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = min(max(utteranceRate, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
    }

    func write(to deliver: @escaping AVSpeechSynthesizer.BufferCallback) {
        synthesizer.write(utterance, toBufferCallback: deliver)
    }

    func stop() {
        // Capturing self keeps the synthesizer alive until it has been told.
        DispatchQueue.main.async { _ = self.synthesizer.stopSpeaking(at: .immediate) }
    }
}
