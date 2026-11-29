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
        #expect(!analyzed.isSilentOrTooShort)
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
        #expect(audio.analyzed().provisionalOffsets().isEmpty)
        #expect(audio.analyzed().lastConfirmedSentence == nil)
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
        let analyzed = Self.manySentences.analyzed(upTo: Self.manySentences.time / 2)
        let whole = Self.manySentences.analyzed()
        let clock = ContinuousClock()
        let wholeTime = clock.measure { _ = whole.wholeTiming() }
        let provisionalTime = clock.measure { _ = analyzed.provisionalOffsets() }
        print("alignment of 80 sentences: whole \(wholeTime), provisional at half \(provisionalTime)")
        #expect(wholeTime < .seconds(2))
        #expect(provisionalTime < .seconds(2))
    }

    // MARK: - Audio that is not whole

    @Test(arguments: [0.2, 0.12, 0.32])
    func aCutResponseIsKeptUpToTheLastPauseThatArrived(secondsPerCharacter: Double) {
        let audio = SyntheticSpeech.response(Self.characters)
        // One second into sentence 4.
        let analyzed = audio.analyzed(upTo: audio.pauses[3].end + 1.0, secondsPerCharacter: secondsPerCharacter)
        #expect(analyzed.lastConfirmedSentence == 3)

        let offsets = analyzed.provisionalOffsets()
        #expect(offsets.count == Self.characters.count)
        for index in 1...4 {
            #expect(abs(offsets[index].time - entry(audio, after: index - 1)) < 1e-9)
            #expect(offsets[index].isEntryPoint)
        }
        // Sentence 5 has not arrived: an estimate after everything that has.
        #expect(offsets[5].confidence == 0)
        #expect(offsets[5].time > analyzed.duration)
    }

    @Test func aPauseThatHasOnlyJustBegunConfirmsNothing() {
        let audio = SyntheticSpeech.response(Self.characters)
        // 100 ms of the pause after sentence 2: it could be a comma.
        #expect(audio.analyzed(upTo: audio.pauses[2].start + 0.10).lastConfirmedSentence == 1)
        // Most of it: only a sentence ends like this.
        #expect(audio.analyzed(upTo: audio.pauses[2].start + 0.50).lastConfirmedSentence == 2)
    }

    @Test func aCutInsideTheFirstSentenceKeepsNothing() {
        let audio = SyntheticSpeech.response(Self.characters)
        let analyzed = audio.analyzed(upTo: 2.0)
        #expect(analyzed.lastConfirmedSentence == nil)
        #expect(analyzed.salvage() == nil)
        #expect(analyzed.provisionalOffsets().dropFirst().allSatisfy { $0.confidence == 0 })
    }

    @Test func aLeftoverThatIsInFactWholeConfirmsItsLastSentence() {
        let audio = SyntheticSpeech.response(Self.characters)
        #expect(audio.analyzed().lastConfirmedSentence == Self.characters.count - 1)
        // Without the trailing silence the last sentence may have been cut.
        #expect(audio.analyzed(upTo: audio.pauses.last!.start).lastConfirmedSentence == Self.characters.count - 2)
    }

    @Test func aCommaPauseAtTheEndOfACutIsNotTakenForTheSentenceEnd() {
        var audio = SyntheticSpeech()
        audio.silence(0.13)
        audio.sentence(20)
        audio.sentence(60) // commas after 2.5 s, 5.1 s, 7.7 s
        audio.sentence(20)
        // Cut just after the second comma's pause.
        let analyzed = audio.analyzed(upTo: audio.pauses[0].end + 5.25)
        #expect(analyzed.lastConfirmedSentence == 0)
    }

    @Test func aSentenceThatLacksItsInnerPauseHasNotEnded() {
        var audio = SyntheticSpeech()
        audio.silence(0.13)
        audio.sentence(20)
        // "……。仿佛也就如此。": the long pause comes after four fifths of the sentence.
        audio.sentence(40, innerPauses: 1, firstPartShare: 0.8)
        audio.sentence(20)
        // The cut comes 30 ms into the pause that closes sentence 1. The pause inside it
        // has arrived whole, and is not its end: a sentence that ended there would have
        // had a long pause inside before.
        let analyzed = audio.analyzed(upTo: audio.pauses[1].start + 0.03)
        #expect(analyzed.lastConfirmedSentence == 0)
        #expect(analyzed.provisionalOffsets()[2].isEntryPoint == false)
        // Once the closing pause has arrived the sentence is kept.
        #expect(audio.analyzed(upTo: audio.pauses[1].end + 0.5).lastConfirmedSentence == 1)
    }

    @Test func twoPausesThatCouldBothEndASentenceMakeItsEndUncertain() {
        // Sentence 2 opens with an exclamation and a long pause ("阿！这不是……").
        func offsets(announced: Bool) -> [StoredPiece.SentenceOffset] {
            var audio = SyntheticSpeech()
            audio.silence(0.13)
            audio.sentence(20)
            audio.sentence(15)
            audio.sentence(15, innerPauses: 1, declaredInnerPauses: announced ? 1 : 0, firstPartShare: 0.15)
            audio.sentence(20)
            return audio.analyzed().wholeTiming().sentenceOffsets!
        }
        // The text says so: every boundary is sure.
        #expect(offsets(announced: true).map(\.isEntryPoint) == [true, true, true, true])
        // It does not: sentence 2 may start at either pause, and is not entered at one.
        let unannounced = offsets(announced: false)
        #expect(unannounced.map(\.isEntryPoint) == [true, true, false, true])
        #expect(unannounced[2].confidence > 0)
    }

    @Test(arguments: [0.3, 1.5], [0.14, 0.2, 0.28])
    func aLongPauseTheTextDoesNotAccountForIsNotTakenForTheEndOfACutSentence(
        secondsAfter: Double, secondsPerCharacter: Double
    ) {
        // Sentence 2 has a long pause a third of the way in that its text does not announce,
        // and the response is cut a little after it: three long pauses where the text so
        // far has room for two. The search ends sentence 2 there, but a sentence of 30
        // characters spoken in 1.6 s, at a third of the pace of the two before it, is not
        // sure to have ended: those two are kept, sentence 2 is asked for again.
        var audio = SyntheticSpeech()
        audio.silence(0.13)
        audio.sentence(20)
        audio.sentence(15)
        audio.sentence(30, innerPauses: 1, declaredInnerPauses: 0, firstPartShare: 0.3)
        audio.sentence(20)
        let stray = audio.analyzed().silences.first { $0.start > audio.pauses[1].end && $0.duration > 0.5 }!
        let analyzed = audio.analyzed(upTo: stray.end + secondsAfter, secondsPerCharacter: secondsPerCharacter)

        #expect(analyzed.lastConfirmedSentence == 1)
        let offsets = analyzed.provisionalOffsets()
        #expect(offsets.map(\.isEntryPoint) == [true, true, true, false])
        for index in 1...2 {
            #expect(abs(offsets[index].time - entry(audio, after: index - 1)) < 1e-9)
        }
    }

    @Test func aSentenceWithAnInnerPauseIsNotEndedAtThatPause() {
        var audio = SyntheticSpeech()
        audio.silence(0.13)
        audio.sentence(20)
        audio.sentence(40, innerPauses: 1)
        audio.sentence(20)
        // The cut comes after the inner pause, half a second into the rest of sentence 1.
        let innerPauseEnd = audio.pauses[0].end + 3.6 + SyntheticSpeech.longPause
        let analyzed = audio.analyzed(upTo: innerPauseEnd + 0.5)
        #expect(analyzed.lastConfirmedSentence == 0)
    }
}
