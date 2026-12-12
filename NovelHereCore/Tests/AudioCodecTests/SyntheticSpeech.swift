import Foundation
import ListeningContracts
@testable import AudioCodec

/// Canonical PCM put together from tone ("speech") and digital silence, with every edge
/// on a 10 ms step, so that the silences the detector reports are exactly the ones built.
struct SyntheticSpeech {
    private(set) var samples: [Float] = []
    /// Where each sentence added with `sentence` ended, and where the pause after it ended.
    private(set) var pauses: [(start: TimeInterval, end: TimeInterval)] = []
    private(set) var sentences: [AlignmentSentence] = []

    /// Speaking time per character of everything built here.
    static let secondsPerCharacter = 0.18
    static let longPause = 0.65

    var time: TimeInterval { CanonicalAudio.seconds(forSamples: samples.count) }

    mutating func silence(_ seconds: TimeInterval) {
        samples.append(contentsOf: repeatElement(0, count: CanonicalAudio.sampleCount(forSeconds: seconds)))
    }

    mutating func speech(_ seconds: TimeInterval, amplitude: Float = 0.2) {
        let start = samples.count
        for index in 0..<CanonicalAudio.sampleCount(forSeconds: seconds) {
            samples.append(amplitude * Float(sin(2 * Double.pi * 220 * Double(start + index) / 24_000)))
        }
    }

    /// One sentence of `characters` characters, spoken at the common rate with a comma's
    /// pause of 100 ms after every 2.5 s, then `pause` seconds of silence. `innerPauses`
    /// long pauses lie inside it, evenly spread; a single one after `firstPartShare` of
    /// the sentence.
    mutating func sentence(
        _ characters: Int, pause: TimeInterval = SyntheticSpeech.longPause, endsSentence: Bool = true,
        innerPauses: Int = 0, declaredInnerPauses: Int? = nil, firstPartShare: Double = 0.5
    ) {
        var remaining = (Double(characters) * Self.secondsPerCharacter * 100).rounded() / 100
        let parts = innerPauses + 1
        for part in 0..<parts {
            let share = parts == 2 && part == 0 ? firstPartShare : 1 / Double(parts - part)
            var stretch = (remaining * share * 100).rounded() / 100
            remaining -= stretch
            while stretch > 2.5 {
                speech(2.5)
                silence(0.1)
                stretch -= 2.6
            }
            speech(max(stretch, 0.2))
            if part + 1 < parts { silence(Self.longPause) }
        }
        let start = time
        silence(pause)
        pauses.append((start, time))
        sentences.append(AlignmentSentence(
            characterCount: characters, endsWithSentenceFinalPunctuation: endsSentence,
            innerPauseCount: declaredInnerPauses ?? innerPauses))
    }

    /// A response as Azure sends it: 130 ms of silence, the sentences, and a last pause
    /// that is the trailing silence.
    static func response(_ characters: [Int]) -> SyntheticSpeech {
        var audio = SyntheticSpeech()
        audio.silence(0.13)
        for count in characters { audio.sentence(count) }
        return audio
    }

    /// The analysis of the first `seconds` (all, when nil), fed in chunks of `chunk` samples.
    func analyzed(
        upTo seconds: TimeInterval? = nil, chunk: Int = 4_800, secondsPerCharacter: Double = 0.2
    ) -> AnalyzedAudio {
        let count = seconds.map { min(CanonicalAudio.sampleCount(forSeconds: $0), samples.count) } ?? samples.count
        var pass = PCMAnalysisPass()
        var index = 0
        while index < count {
            let end = min(count, index + chunk)
            pass.add(Array(samples[index..<end]))
            index = end
        }
        return AnalyzedAudio(pass: pass, sentences: sentences, secondsPerCharacter: secondsPerCharacter)
    }
}

extension AnalyzedAudio {
    /// The last sentence whose end the alignment of audio that is not whole confirms:
    /// while a response arrives, audio is entered at the ends up to it.
    var lastConfirmedSentence: Int? {
        let minimumSilence = SentenceTiming.minimumEntrySilenceSeconds(speed: speed)
        return alignment(isComplete: false).placements.lastIndex {
            guard let placement = $0 else { return false }
            return placement.certainty >= SentenceTiming.entryConfidence && placement.silence.duration >= minimumSilence
        }
    }
}
