import Foundation
import ListeningContracts
import Testing
@testable import AudioCodec

// design-2 §1.7: the aligner's pause thresholds were tuned on 1× audio. Azure's prosody rate
// shortens pauses too (about 0.43 s of closing silence at 1.5×), so until run B measures it
// every absolute threshold is divided by the speed above 1×: the default long pause, the
// shortest sure end of audio that is not whole, and the shortest silence audio may be entered
// at. Below 1× the 1× values stay: slower speech has longer pauses, which they still find.
//
// The fixtures are the synthetic speech of `SyntheticSpeech` with every length (speech and
// silence) scaled as a voice at that speed would say it.

/// `SyntheticSpeech` at another speed: every length times `scale` (0.5 for 2×, 2 for 0.5×),
/// on the same 10 ms grid.
private struct ScaledSpeech {
    let scale: Double
    private(set) var samples: [Float] = []
    private(set) var sentences: [AlignmentSentence] = []

    var time: TimeInterval { CanonicalAudio.seconds(forSamples: samples.count) }

    private func scaled(_ seconds: TimeInterval) -> TimeInterval {
        (seconds * scale * 100).rounded() / 100
    }

    mutating func silence(_ seconds: TimeInterval) {
        samples.append(contentsOf: repeatElement(0, count: CanonicalAudio.sampleCount(forSeconds: scaled(seconds))))
    }

    mutating func speech(_ seconds: TimeInterval) {
        let start = samples.count
        for index in 0..<CanonicalAudio.sampleCount(forSeconds: scaled(seconds)) {
            samples.append(0.2 * Float(sin(2 * Double.pi * 220 * Double(start + index) / 24_000)))
        }
    }

    /// A sentence at `SyntheticSpeech`'s rate with a comma's pause every 2.5 s, then
    /// `pause` (at 1×).
    mutating func sentence(_ characters: Int, pause: TimeInterval = SyntheticSpeech.longPause) {
        var stretch = (Double(characters) * SyntheticSpeech.secondsPerCharacter * 100).rounded() / 100
        while stretch > 2.5 {
            speech(2.5)
            silence(0.1)
            stretch -= 2.6
        }
        speech(max(stretch, 0.2))
        silence(pause)
        sentences.append(AlignmentSentence(characterCount: characters, endsWithSentenceFinalPunctuation: true))
    }

    /// Azure's 130 ms in front, then the sentences; `pauses[i]` after sentence i.
    static func response(_ characters: [Int], pauses: [TimeInterval], scale: Double) -> ScaledSpeech {
        var audio = ScaledSpeech(scale: scale)
        audio.silence(0.13)
        for (index, count) in characters.enumerated() { audio.sentence(count, pause: pauses[index]) }
        return audio
    }

    /// The analysis of the first `fraction` of the audio, as audio made at `speed`.
    func analyzed(speed: Double, upTo fraction: Double = 1) -> AnalyzedAudio {
        let count = Int(Double(samples.count) * fraction)
        var pass = PCMAnalysisPass()
        var index = 0
        while index < count {
            let end = min(count, index + 4_800)
            pass.add(Array(samples[index..<end]))
            index = end
        }
        return AnalyzedAudio(
            pass: pass, sentences: sentences, secondsPerCharacter: SyntheticSpeech.secondsPerCharacter * scale, speed: speed)
    }
}

@Suite struct SentenceAlignerSpeedTests {
    static let characters = [20, 18, 35, 22, 60, 25]
    /// A long pause after every sentence: 0.65 s at 1×, 0.325 s at 2×, 1.3 s at 0.5×.
    static let pauses = Array(repeating: SyntheticSpeech.longPause, count: 6)

    private func entryPoints(_ audio: AnalyzedAudio) -> [Bool] {
        (audio.wholeTiming().sentenceOffsets ?? []).map(\.isEntryPoint)
    }

    private func response(scale: Double) -> ScaledSpeech {
        ScaledSpeech.response(Self.characters, pauses: Self.pauses, scale: scale)
    }

    @Test func theThresholdsAreDividedAboveOneTimesOnly() {
        #expect(SentenceTiming.pauseDivisor(speed: 2) == 2)
        #expect(SentenceTiming.pauseDivisor(speed: 1.5) == 1.5)
        #expect(SentenceTiming.pauseDivisor(speed: 0.5) == 1)
        #expect(SentenceTiming.pauseDivisor(speed: .nan) == 1)
        #expect(abs(SentenceTiming.minimumEntrySilenceSeconds(speed: 2) - 0.06) < 1e-12)
        #expect(SentenceTiming.minimumEntrySilenceSeconds(speed: 0.5) == SentenceTiming.minimumEntrySilenceSeconds)
        let fast = SentenceAligner(sentences: [], silences: [], sampleCount: 0, isComplete: true, secondsPerCharacter: 0.1, speed: 2)
        #expect(fast.defaultPause == 0.3)
        #expect(fast.minimumSureEndWhenNotWhole == 0.225)
        #expect(abs(fast.minimumEntrySilence - 0.06) < 1e-12)
        let slow = SentenceAligner(sentences: [], silences: [], sampleCount: 0, isComplete: true, secondsPerCharacter: 0.4, speed: 0.5)
        #expect(slow.defaultPause == SentenceAligner.defaultPauseSeconds)
        #expect(slow.minimumSureEndWhenNotWhole == SentenceAligner.minimumSureEndSecondsWhenNotWhole)
    }

    /// A sentence end in a 0.1 s silence (a 0.2 s pause said at 2×) may be entered in 2×
    /// audio, not in 1× audio.
    @Test func theEntrySilenceAtTwiceTheSpeed() {
        let silence = SilenceRun(startSample: 24_000, sampleCount: 2_400, depthDBFS: -80)
        let atTwo = SentenceAlignment.Placement(
            silence: silence, certainty: 0.9, minimumEntrySilence: SentenceTiming.minimumEntrySilenceSeconds(speed: 2))
        let atOne = SentenceAlignment.Placement(silence: silence, certainty: 0.9)
        #expect(atTwo.isConfirmed)
        #expect(!atOne.isConfirmed)
    }

    /// At 2× (and 0.5×) the aligner finds the same entry points in a whole response as at 1×.
    @Test func aWholeResponseAtOtherSpeedsHasTheSameEntryPoints() {
        let reference = entryPoints(response(scale: 1).analyzed(speed: 1))
        #expect(reference == Array(repeating: true, count: Self.characters.count))
        #expect(entryPoints(response(scale: 0.5).analyzed(speed: 2)) == reference)
        #expect(entryPoints(response(scale: 2).analyzed(speed: 0.5)) == reference)
    }

    /// A response cut in its fifth sentence: at 2× the sure ends of audio that is not whole
    /// are found again with the divided thresholds (0.325 s pauses against 0.225 s). With the
    /// 1× thresholds none is (they need 0.45 s), so a salvage would keep nothing: the reason
    /// for the division. At 0.5× the 1× thresholds find them.
    @Test func aCutResponseKeepsItsSureEndsAtEverySpeed() {
        let cut = 0.8
        let reference = response(scale: 1).analyzed(speed: 1, upTo: cut).lastConfirmedSentence
        #expect(reference != nil)
        #expect(response(scale: 0.5).analyzed(speed: 2, upTo: cut).lastConfirmedSentence == reference)
        #expect(response(scale: 0.5).analyzed(speed: 1, upTo: cut).lastConfirmedSentence == nil)
        #expect(response(scale: 2).analyzed(speed: 0.5, upTo: cut).lastConfirmedSentence == reference)
    }

    /// The closing silence of a whole answer follows the same rule (`verdict(speed:)`).
    @Test func theVerdictOfAWholeAnswerAtTwiceTheSpeed() {
        let fast = response(scale: 0.5)
        #expect(fast.analyzed(speed: 2).verdict(speed: 2) == .whole)
        #expect(fast.analyzed(speed: 2).verdict(speed: 1) == .cut)
    }
}
