import Foundation
import ListeningContracts
import Testing
@testable import AudioCodec

@Suite struct SilenceDetectorTests {
    private func detect(_ samples: [Float], chunk: Int = 1_000) -> (ended: [SilenceRun], open: SilenceRun?) {
        var detector = SilenceDetector()
        var ended: [SilenceRun] = []
        var index = 0
        while index < samples.count {
            let end = min(samples.count, index + chunk)
            ended += detector.add(Array(samples[index..<end]))
            index = end
        }
        return (ended, detector.openRun)
    }

    @Test func silencesAreReportedWithStartLengthAndDepth() {
        var audio = SyntheticSpeech()
        audio.silence(0.13)
        audio.speech(1.0)
        audio.silence(0.65)
        audio.speech(0.5)
        audio.silence(0.30)
        let found = detect(audio.samples)
        #expect(found.ended == [
            SilenceRun(startSample: 0, sampleCount: 3_120, depthDBFS: -120),
            SilenceRun(startSample: 27_120, sampleCount: 15_600, depthDBFS: -120),
        ])
        // The audio ends in the third one.
        #expect(found.open == SilenceRun(startSample: 54_720, sampleCount: 7_200, depthDBFS: -120))
        #expect(found.ended[1].start == 1.13 && found.ended[1].duration == 0.65 && found.ended[1].end == 1.78)
    }

    @Test(arguments: [1, 239, 240, 241, 7_777])
    func theRunsDoNotDependOnHowTheSamplesWereCut(chunk: Int) {
        let audio = SyntheticSpeech.response([12, 30, 9])
        let reference = detect(audio.samples, chunk: audio.samples.count)
        let found = detect(audio.samples, chunk: chunk)
        #expect(found.ended == reference.ended)
        #expect(found.open == reference.open)
    }

    @Test func aDipShorterThanSixtyMillisecondsIsNotASilence() {
        var audio = SyntheticSpeech()
        audio.speech(0.5)
        audio.silence(0.05)
        audio.speech(0.5)
        audio.silence(0.06)
        audio.speech(0.5)
        let found = detect(audio.samples)
        #expect(found.ended.map(\.duration) == [0.06])
        #expect(found.open == nil)
    }

    @Test func quietIsMeasuredAgainstMinusFiftyDecibels() {
        // A tone at -54 dBFS RMS is silence, with its depth; one at -46 dBFS is sound.
        var quiet = SyntheticSpeech()
        quiet.speech(0.5)
        quiet.speech(0.5, amplitude: 0.0028)
        quiet.speech(0.5)
        let found = detect(quiet.samples)
        #expect(found.ended.count == 1)
        #expect(found.ended.first.map { abs($0.depthDBFS - -54.1) < 0.2 } == true)

        var audible = SyntheticSpeech()
        audible.speech(0.5)
        audible.speech(0.5, amplitude: 0.0071)
        audible.speech(0.5)
        #expect(detect(audible.samples).ended.isEmpty)
    }

    @Test func theOpenRunCountsAWindowThatIsNotFullYet() {
        var audio = SyntheticSpeech()
        audio.speech(0.5)
        audio.silence(0.1)
        // 100 ms and 100 samples of silence, then nothing more.
        let samples = audio.samples + [Float](repeating: 0, count: 100)
        #expect(detect(samples).open == SilenceRun(startSample: 12_000, sampleCount: 2_500, depthDBFS: -120))
        // A loud window that is not full yet ends the run before it.
        let loud = audio.samples + [Float](repeating: 0.5, count: 100)
        #expect(detect(loud).open == SilenceRun(startSample: 12_000, sampleCount: 2_400, depthDBFS: -120))
    }
}

@Suite struct AlignmentSentenceTests {
    @Test func theEndOfASentenceIsReadFromItsText() {
        #expect(AlignmentSentence(ttsText: "我的心禁不住悲凉起来了。").endsWithSentenceFinalPunctuation)
        #expect(AlignmentSentence(ttsText: "“你来了？”").endsWithSentenceFinalPunctuation)
        #expect(AlignmentSentence(ttsText: "He said: \"Stop!\" ").endsWithSentenceFinalPunctuation)
        #expect(AlignmentSentence(ttsText: "他说……").endsWithSentenceFinalPunctuation)
        #expect(!AlignmentSentence(ttsText: "时候既然是深冬；").endsWithSentenceFinalPunctuation)
        #expect(!AlignmentSentence(ttsText: "于是我自己解释说：").endsWithSentenceFinalPunctuation)
        #expect(!AlignmentSentence(ttsText: "一段没有标点的话").endsWithSentenceFinalPunctuation)
    }

    @Test func charactersAndInnerPausesAreCounted() {
        let merged = AlignmentSentence(ttsText: "阿！这不是我二十年来时时记得的故乡？")
        #expect(merged.characterCount == 18)
        #expect(merged.innerPauseCount == 1)
        #expect(merged.endsWithSentenceFinalPunctuation)

        #expect(AlignmentSentence(ttsText: "“我们便可以走了。”母亲说。").innerPauseCount == 1)
        #expect(AlignmentSentence(ttsText: "什么？！真的……是吗。").innerPauseCount == 2)
        #expect(AlignmentSentence(ttsText: "我的故乡好得多了。").innerPauseCount == 0)
        // A full stop inside a number or an abbreviation is not a pause.
        let english = AlignmentSentence(ttsText: "Pi is 3.14 in the U.S.A. Really? Yes.")
        #expect(english.innerPauseCount == 2)
        #expect(english.endsWithSentenceFinalPunctuation)
        // Never less than one character.
        #expect(AlignmentSentence(ttsText: "").characterCount == 1)
        #expect(AlignmentSentence(characterCount: 0, innerPauseCount: -3) == AlignmentSentence(characterCount: 1))
    }
}
