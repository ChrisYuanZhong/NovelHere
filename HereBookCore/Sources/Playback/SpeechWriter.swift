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

/// One sentence on one `AVSpeechSynthesizer` of its own, at the listening speed.
///
/// Made by `SystemVoiceProvider.render` per call. `AVSpeechSynthesizer` is not `Sendable`:
/// it is told to write once, by the session, and to stop on the main thread, where the
/// system runs its callbacks; that is what the unchecked `Sendable` stands on.
final class SystemSpeechWriter: SpeechWriter, @unchecked Sendable {
    private let synthesizer = AVSpeechSynthesizer()
    private let utterance: AVSpeechUtterance

    init(text: String, voice: AVSpeechSynthesisVoice, speed: Double = 1) {
        utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = Self.utteranceRate(speed: speed)
    }

    /// `AVSpeechUtterance.rate` for a listening speed: the default rate at 1x, the maximum
    /// at 2x, proportionally below 1x.
    static func utteranceRate(speed: Double) -> Float {
        let normal = AVSpeechUtteranceDefaultSpeechRate
        let speed = Float(min(max(speed, 0.5), 2))
        if speed <= 1 { return max(normal * speed, AVSpeechUtteranceMinimumSpeechRate) }
        return normal + (AVSpeechUtteranceMaximumSpeechRate - normal) * (speed - 1)
    }

    func write(to deliver: @escaping AVSpeechSynthesizer.BufferCallback) {
        synthesizer.write(utterance, toBufferCallback: deliver)
    }

    func stop() {
        // Capturing self keeps the synthesizer alive until it has been told.
        DispatchQueue.main.async { _ = self.synthesizer.stopSpeaking(at: .immediate) }
    }
}
