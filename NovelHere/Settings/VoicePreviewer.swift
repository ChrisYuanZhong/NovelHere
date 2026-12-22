import AVFAudio
import ListeningContracts
import Observation
import Playback

/// The preview button of 本地语音 (PLAN 6.8): speaks `VoiceSample` with the system voice
/// chosen by identifier (never by language), one preview at a time, at the listening speed
/// (design-2 §1.9), so the preview sounds as the book will.
@Observable
final class VoicePreviewer {
    /// The voice speaking now; nil when none is.
    private(set) var speakingVoiceID: String?

    @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private let delegate = PreviewDelegate()
    /// The utterance whose end clears `speakingVoiceID`; an older one's end arrives late
    /// when a preview replaces another.
    @ObservationIgnored private var current: ObjectIdentifier?
    /// The audio session, given back when the preview ends.
    @ObservationIgnored private var hold: SampleAudioHold?

    init() {
        delegate.owner = self
        synthesizer.delegate = delegate
    }

    /// Starts the voice's preview at the listening speed `speed` (`PlaybackRate`), or stops
    /// it when it is the one speaking. The utterance rate comes from the measured table
    /// the book's on-device speech uses (`LocalSpeechRate`). The caller activates the audio
    /// session (`hold`) first: without it the synthesizer is silent while the phone is in
    /// silent mode.
    func toggle(_ voice: LocalVoice, speed: Double, hold: SampleAudioHold) {
        endHold()
        self.hold = hold
        if speakingVoiceID == voice.id {
            stop()
            return
        }
        synthesizer.stopSpeaking(at: .immediate)
        guard let systemVoice = AVSpeechSynthesisVoice(identifier: voice.id) else {
            stop()
            return
        }
        let utterance = AVSpeechUtterance(string: VoiceSample.text(for: voice.language))
        utterance.voice = systemVoice
        utterance.rate = LocalSpeechRate.utteranceRate(for: PlaybackRate.normalized(speed))
        current = ObjectIdentifier(utterance)
        speakingVoiceID = voice.id
        synthesizer.speak(utterance)
    }

    func stop() {
        current = nil
        speakingVoiceID = nil
        synthesizer.stopSpeaking(at: .immediate)
        endHold()
    }

    private func endHold() {
        hold?.end()
        hold = nil
    }

    fileprivate func ended(_ utterance: ObjectIdentifier) {
        guard utterance == current else { return }
        current = nil
        speakingVoiceID = nil
        endHold()
    }
}

/// Hears the end of an utterance (finished or canceled), from whatever thread the system
/// calls on, and hands it to the previewer on the main actor (where `owner` lives).
@MainActor
private final class PreviewDelegate: NSObject, AVSpeechSynthesizerDelegate {
    weak var owner: VoicePreviewer?

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        end(ObjectIdentifier(utterance))
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        end(ObjectIdentifier(utterance))
    }

    private nonisolated func end(_ utterance: ObjectIdentifier) {
        Task { @MainActor in self.owner?.ended(utterance) }
    }
}
