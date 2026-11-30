import AudioCodec
import Foundation
import ListeningContracts
import ListeningShared
import TTSPlanning

/// Renders one sentence with the best on-device voice that works (PLAN 6.8), walking
/// `LocalVoiceSelection.candidates`:
/// - `voiceNotInstalled`: the identifier went stale (the system can replace a voice by
///   another tier of it), so the installed list is read again and the choice made again;
/// - `producedNoAudio` (the watchdog) and any other failure: the voice is reported as failed,
///   the coordinator excludes it for the session, and the next one is tried;
/// - `nothingToSay`: not the voice's fault; the sentence is passed over.
///
/// A sentence that ends with sentence-final punctuation is given the voice's pause after
/// it (`withSentencePause`), so sentences queued one after another pause as the voice does
/// between sentences it speaks together.
///
/// Runs outside the coordinator's gate, in a task of its own: a render takes about as long
/// as speaking the sentence, and a broken voice the watchdog's time.
enum LocalSpeech {
    enum Outcome: Sendable {
        /// The sentence with its pause, the voice that spoke it, and how loud it is
        /// (`SpeechLevelMeter`, measured here rather than on the main actor).
        case rendered(PCMChunk, LocalVoice, levelDBFS: Double?)
        case nothingToSay
        /// No installed voice could render it.
        case noVoice
        case canceled
    }

    struct Result: Sendable {
        var outcome: Outcome
        /// Voices that produced no audio this time.
        var failedVoices: Set<String>
    }

    /// `rate` is the listening speed (design-2 §1.9): the voice speaks at it, so a sentence
    /// rendered ahead knows its own speed.
    static func render(
        _ text: String, provider: any LocalVoiceProvider, preferredID: String?, language: String?, excluding: Set<String>,
        rate: Double = PlaybackRate.normal
    ) async -> Result {
        var failed: Set<String> = []
        var stale: Set<String> = []
        var installed = await provider.installedVoices()
        while !Task.isCancelled {
            let candidates = LocalVoiceSelection.candidates(
                installed: installed, preferredID: preferredID, language: language,
                excluding: excluding.union(failed).union(stale))
            guard let voice = candidates.first else { return Result(outcome: .noVoice, failedVoices: failed) }
            do {
                let chunk = try await provider.render(text, voiceID: voice.id, rate: rate)
                let level = SpeechLevelMeter.level(of: chunk.samples)
                return Result(
                    outcome: .rendered(withSentencePause(chunk, after: text), voice, levelDBFS: level), failedVoices: failed)
            } catch LocalVoiceError.voiceNotInstalled {
                stale.insert(voice.id)
                installed = await provider.installedVoices()
            } catch LocalVoiceError.nothingToSay {
                return Result(outcome: .nothingToSay, failedVoices: failed)
            } catch is CancellationError {
                break
            } catch {
                failed.insert(voice.id)
            }
        }
        return Result(outcome: .canceled, failedVoices: failed)
    }

    /// `chunk` ending in at least `JoinPolicy.localSentencePauseSeconds` of silence when
    /// `text` ends with sentence-final punctuation (`AlignmentSentence`, as the aligner and
    /// the cloud joins read it); as it is otherwise, where the voice pauses briefly or not
    /// at all.
    static func withSentencePause(_ chunk: PCMChunk, after text: String) -> PCMChunk {
        guard AlignmentSentence(ttsText: text).endsWithSentenceFinalPunctuation else { return chunk }
        var detector = SilenceDetector()
        _ = detector.add(chunk.samples)
        var trailing = 0
        if let run = detector.openRun, run.endSample == detector.sampleCount { trailing = run.sampleCount }
        let missing = CanonicalAudio.sampleCount(forSeconds: JoinPolicy.localSentencePauseSeconds) - trailing
        guard missing > 0 else { return chunk }
        return PCMChunk(startSample: chunk.startSample, samples: chunk.samples + [Float](repeating: 0, count: missing))
    }
}

/// What the coordinator keeps about the on-device voice.
struct LocalSpeechState {
    struct Rendered {
        let ttsText: String
        let chunk: PCMChunk
        let voice: LocalVoice
        let levelDBFS: Double?
        /// The listening speed it was rendered at.
        var rate: Double = PlaybackRate.normal
    }

    struct Pending {
        let position: SentencePosition
        let task: Task<Void, Never>
        /// The listening speed it is being rendered at.
        var rate: Double = PlaybackRate.normal
    }

    /// Sentences rendered ahead in memory, not yet queued (PLAN 6.7 hand-off step 2).
    var rendered: [SentencePosition: Rendered] = [:]
    var pending: Pending?
    /// Voices that produced no audio in this session (PLAN 6.8 watchdog).
    var excludedVoices: Set<String> = []
    /// Sentences the voice had nothing to say for: passed over.
    var nothingToSay: Set<SentencePosition> = []
    /// No installed voice can speak: waiting for the cloud is all there is.
    var isUnavailable = false
    /// The voice of the last sentence rendered.
    var lastVoice: LocalVoice?
    /// The voice that would speak the open book now (`LocalVoiceSelection.candidates`'
    /// first), looked up at open, after the pick changed and on return to the foreground:
    /// what the player names before anything has played (`voiceInUse`).
    var expectedVoice: LocalVoice?
    private var renderedSeconds: TimeInterval = 0
    private var renderedCharacters = 0

    /// The listening speed the running pace was measured at; a render at another speed
    /// starts the measurement again (design-2 §1.9).
    private var measuredRate = PlaybackRate.normal

    /// Listening seconds per character of TTS text at `rate`, measured on what was rendered
    /// at that speed; before the first such sentence, the default pace at `rate`
    /// (`LocalVoicePlayhead.secondsPerCharacter`).
    func secondsPerCharacter(at rate: Double) -> TimeInterval {
        if renderedCharacters > 0, measuredRate == rate { return renderedSeconds / Double(renderedCharacters) }
        return BufferPolicy.defaultSecondsPerCharacter / max(rate, 0.01)
    }

    mutating func measure(_ chunk: PCMChunk, characters: Int, rate: Double = PlaybackRate.normal) {
        if rate != measuredRate { resetPace(to: rate) }
        renderedSeconds += chunk.duration
        renderedCharacters += max(characters, 0)
    }

    /// Forgets the running pace: the speed changed.
    mutating func resetPace(to rate: Double) {
        measuredRate = rate
        renderedSeconds = 0
        renderedCharacters = 0
    }

    /// Forgets what was rendered for a playhead that is no longer there.
    mutating func discardAhead() {
        pending?.task.cancel()
        pending = nil
        rendered = [:]
    }
}
