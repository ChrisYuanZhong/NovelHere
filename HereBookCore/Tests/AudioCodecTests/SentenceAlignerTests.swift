import Foundation
import ListeningContracts
import Testing
import TTSPlanning
@testable import AudioCodec

/// The aligner on audio whose sentence boundaries are known because the test built them.
@Suite struct SentenceAlignerTests {
    static let characters = [20, 8, 35, 12, 60, 25]

    /// Where sentence `index + 1` must be entered: 50 ms before the pause after `index` ends.
    private func entry(_ audio: SyntheticSpeech, after index: Int) -> TimeInterval {
        audio.pauses[index].end - SentenceAligner.entryLeadSeconds
    }

    @Test func everyBoundaryOfAWholeResponseIsFoundExactly() {
        let audio = SyntheticSpeech.response(Self.characters)
        let analyzed = audio.analyzed()
        let timing = analyzed.wholeTiming()
        let offsets = try! #require(timing.sentenceOffsets)

        #expect(offsets.count == Self.characters.count)
        #expect(offsets[0] == StoredPiece.SentenceOffset(time: 0, confidence: 1))
        for index in 1..<offsets.count {
            #expect(abs(offsets[index].time - entry(audio, after: index - 1)) < 1e-9, "sentence \(index)")
            #expect(offsets[index].confidence > 0.8)
            #expect(offsets[index].isEntryPoint)
        }
        #expect(timing.duration == audio.time)
        #expect(abs(timing.speechEnd! - audio.pauses.last!.start) < 1e-9)
        #expect(abs(analyzed.leadSilence - 0.13) < 1e-9)
        #expect(abs(analyzed.trailingSilence - SyntheticSpeech.longPause) < 1e-9)
    }

    @Test(arguments: [1, 479, 480, 4_801, 1_000_000])
    func theResultDoesNotDependOnHowTheSamplesWereCut(chunk: Int) {
        let audio = SyntheticSpeech.response(Self.characters)
        let reference = audio.analyzed()
        let analyzed = audio.analyzed(chunk: chunk)
        #expect(analyzed.wholeTiming() == reference.wholeTiming())
        #expect(analyzed.silences == reference.silences)
        #expect(analyzed.speechLevelDBFS == SpeechLevelMeter.level(of: audio.samples))
    }

    @Test func aBoundaryWithoutAPauseIsAnEstimateAndMergesItsSentences() {
        var audio = SyntheticSpeech()
        audio.silence(0.13)
        audio.sentence(20)
        audio.sentence(30, pause: 0) // the voice runs straight on into the next sentence
        audio.sentence(25)
        audio.sentence(15)
        let offsets = audio.analyzed().wholeTiming().sentenceOffsets!

        // Sentence 2 starts somewhere in the speech of sentences 1 and 2: not an entry.
        #expect(offsets[2].confidence < SentenceTiming.entryConfidence)
        #expect(!offsets[2].isEntryPoint)
        #expect(abs(offsets[2].time - audio.pauses[1].end) < 1.0)
        #expect(offsets[2].time > offsets[1].time && offsets[2].time < offsets[3].time)
        // The others are untouched by it.
        for index in [1, 3] {
            #expect(abs(offsets[index].time - entry(audio, after: index - 1)) < 1e-9)
            #expect(offsets[index].isEntryPoint)
        }
    }

    @Test func aPauseThatIsTooShortToEnterIsNeverAnEntryPoint() {
        var audio = SyntheticSpeech()
        audio.silence(0.13)
        audio.sentence(20)
        audio.sentence(30, pause: 0.09)
        audio.sentence(25)
        let offsets = audio.analyzed().wholeTiming().sentenceOffsets!
        #expect(offsets[1].isEntryPoint)
        #expect(!offsets[2].isEntryPoint)
    }

    @Test func aLongPauseInsideASentenceDoesNotMoveTheBoundaries() {
        var audio = SyntheticSpeech()
        audio.silence(0.13)
        audio.sentence(20)
        audio.sentence(40, innerPauses: 1, declaredInnerPauses: 0) // a pause nobody announced
        audio.sentence(25)
        audio.sentence(30)
        let analyzed = audio.analyzed()
        let offsets = analyzed.wholeTiming().sentenceOffsets!
        // Whatever the aligner is sure of is right; nothing is entered at the extra pause.
        for index in 1..<offsets.count where offsets[index].isEntryPoint {
            #expect(abs(offsets[index].time - entry(audio, after: index - 1)) < 1e-9, "sentence \(index)")
        }
        // The boundaries away from the extra pause are sure.
        #expect(offsets[1].isEntryPoint)
        #expect(offsets[3].isEntryPoint)
    }

    @Test func aLongPauseTheTextAnnouncesInsideASentenceIsExpected() {
        var audio = SyntheticSpeech()
        audio.silence(0.13)
        audio.sentence(20)
        audio.sentence(40, innerPauses: 1)
        audio.sentence(25)
        audio.sentence(18, innerPauses: 1)
        audio.sentence(30)
        let offsets = audio.analyzed().wholeTiming().sentenceOffsets!
        for index in 1..<offsets.count {
            #expect(abs(offsets[index].time - entry(audio, after: index - 1)) < 1e-9, "sentence \(index)")
            #expect(offsets[index].confidence > 0.8)
        }
    }

    @Test func shortSentencesTheSplitterMergedTakeTheTimeOfTheirPauses() {
        // "是。好。走吧。": eight characters that are three sentences to the voice, so more
        // than half of the unit's time is pauses.
        var audio = SyntheticSpeech()
        audio.silence(0.13)
        audio.sentence(20)
        audio.sentence(8, innerPauses: 2)
        audio.sentence(9, innerPauses: 2)
        audio.sentence(20)
        audio.sentence(15)
        let offsets = audio.analyzed().wholeTiming().sentenceOffsets!
        for index in 1..<offsets.count {
            #expect(abs(offsets[index].time - entry(audio, after: index - 1)) < 1e-9, "sentence \(index)")
            // As sure as between plain sentences: the pauses inside are time that was
            // expected, not speech that ran long.
            #expect(offsets[index].confidence > 0.95)
        }
    }

    @Test func aSentenceThatDoesNotEndWithAFullStopIsPlacedAtAShorterPause() {
        // Sentence 1 was cut by length and ends with a comma; the voice pauses 350 ms.
        var audio = SyntheticSpeech()
        audio.silence(0.13)
        audio.sentence(20)
        audio.sentence(12, pause: 0.35, endsSentence: false)
        audio.sentence(12)
        audio.sentence(15)
        let offsets = audio.analyzed().wholeTiming().sentenceOffsets!
        #expect(abs(offsets[2].time - entry(audio, after: 1)) < 1e-9)
        #expect(offsets[2].isEntryPoint)
    }

    @Test func confidenceIsHighExactlyWhereTheOffsetLiesInASilenceLongEnoughToEnter() {
        var audio = SyntheticSpeech()
        audio.silence(0.13)
        audio.sentence(20)
        audio.sentence(30, pause: 0)
        audio.sentence(25, pause: 0.09)
        audio.sentence(22)
        audio.sentence(15)
        let analyzed = audio.analyzed()
        let offsets = analyzed.wholeTiming().sentenceOffsets!
        for offset in offsets.dropFirst() where offset.isEntryPoint {
            let sample = CanonicalAudio.sampleCount(forSeconds: offset.time)
            let silence = analyzed.silences.first { $0.startSample <= sample && sample < $0.endSample }
            #expect((silence?.duration ?? 0) >= SentenceTiming.minimumEntrySilenceSeconds)
        }
        #expect(offsets.map(\.isEntryPoint) == [true, true, false, false, true])
    }

    @Test func aPieceOfOneSentenceNeedsNoBoundary() {
        let audio = SyntheticSpeech.response([30])
        let timing = audio.analyzed().wholeTiming()
        #expect(timing.sentenceOffsets == [StoredPiece.SentenceOffset(time: 0, confidence: 1)])
        #expect(abs(timing.speechEnd! - audio.pauses[0].start) < 1e-9)
    }

    @Test func withoutSentencesThereAreNoOffsets() {
        var audio = SyntheticSpeech()
        audio.silence(0.13)
        audio.speech(3)
        audio.silence(0.64)
        #expect(audio.analyzed().wholeTiming().sentenceOffsets == nil)
    }

    /// A 1,000-character piece of short sentences: the most boundaries a request has.
    static let manySentences = SyntheticSpeech.response(Array(repeating: [9, 14, 8, 21, 11], count: 16).flatMap { $0 })

    @Test func manySentencesAreAlignedExactly() {
        let audio = Self.manySentences
        let offsets = audio.analyzed().wholeTiming().sentenceOffsets!
        #expect(offsets.count == 80)
        for index in 1..<offsets.count {
            #expect(abs(offsets[index].time - entry(audio, after: index - 1)) < 1e-9)
            #expect(offsets[index].isEntryPoint)
        }
    }

    /// Wall-clock time depends on the machine and its load, so it is measured only when
    /// asked for: HB_ALIGN_TIMING=1.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HB_ALIGN_TIMING"] != nil))
    func manySentencesAreAlignedInGoodTime() {
        let whole = Self.manySentences.analyzed()
        let clock = ContinuousClock()
        let wholeTime = clock.measure { _ = whole.wholeTiming() }
        print("alignment of 80 sentences: \(wholeTime)")
        #expect(wholeTime < .seconds(2))
    }
}
