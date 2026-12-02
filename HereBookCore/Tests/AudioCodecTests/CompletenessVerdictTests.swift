import Foundation
import ListeningContracts
import Testing
@testable import AudioCodec

/// `AnalyzedAudio.verdict(speed:)`: a 2xx answer that the transport reported complete is
/// judged by its audio, because every whole Azure answer ends in a long silence and a cut
/// one, as a rule, does not (docs/spikes/streaming-decode.md, "Is the response whole?").
@Suite struct CompletenessVerdictTests {
    static let sentences = alignmentSentences(for: Fixture.text)

    private func analyze(_ mp3: Data) async throws -> AnalyzedAudio {
        try await PieceAnalyzer.analyze(bytes: GrowingBytes(mp3, ended: true), sentences: Self.sentences)
    }

    /// The fixture's first `frames` frames.
    private func frames(_ count: Int) -> Data {
        Data(Fixture.mp3.prefix(count * Fixture.frameLength))
    }

    @Test func aWholeAnswerIsWhole() async throws {
        let audio = try await analyze(Fixture.mp3)
        #expect(audio.trailingSilence >= AnalyzedAudio.minimumTrailingSilenceSeconds + 0.1)
        #expect(audio.endsLikeAWholeAnswer(speed: 1))
        #expect(audio.verdict(speed: 1) == .whole)
    }

    /// Decision 78, measured at the owner's 96 kbit/s through the app's transport and its
    /// streaming analysis (docs/spikes/streaming-decode.md): the shortest closing silence of
    /// 12 whole answers at each speed, and the longest silence a cut inside speech or a
    /// comma pause ended in. The threshold keeps a third of the shortest whole answer's
    /// silence as margin and stays above every such cut.
    @Test(arguments: [
        (speed: 1.0, shortestWhole: 0.584, longestCut: 0.270),
        (speed: 1.25, shortestWhole: 0.470, longestCut: 0.228),
        (speed: 1.5, shortestWhole: 0.404, longestCut: 0.206),
        (speed: 2.0, shortestWhole: 0.300, longestCut: 0.144),
    ])
    func theThresholdSitsBetweenWholeAnswersAndCutsAtEverySpeed(speed: Double, shortestWhole: Double, longestCut: Double) {
        let needed = AnalyzedAudio.minimumTrailingSilence(speed: speed)
        #expect(abs(needed - 0.4 / speed) < 1e-12)
        #expect(needed <= shortestWhole * 0.7)
        #expect(needed > longestCut)
        // The rule before decision 80 (0.5 s) left whole answers 0.05 to 0.08 s.
        #expect(shortestWhole - 0.5 / speed < 0.09)
    }

    /// Below 1x the closing silence is longer, and the 1x figure stands.
    @Test func belowOneTimesTheOneTimesFigureStands() {
        #expect(AnalyzedAudio.minimumTrailingSilence(speed: 0.6) == AnalyzedAudio.minimumTrailingSilenceSeconds)
        #expect(AnalyzedAudio.minimumTrailingSilence(speed: .nan) == AnalyzedAudio.minimumTrailingSilenceSeconds)
        #expect(AnalyzedAudio.minimumTrailingSilenceSeconds == 0.4)
    }

    /// design-2 §1.7: the server's closing silence shrinks with the prosody rate (about
    /// 0.43 s at 1.5x), so the silence a whole answer ends in is divided by speeds above 1x.
    @Test func theClosingSilenceIsDividedBySpeedsAboveOneTimes() async throws {
        // The fixture without its last 10 frames: about 0.4 s of its closing silence left.
        let audio = try await analyze(frames(Fixture.frameCount - 10))
        #expect(audio.trailingSilence > 0.34 && audio.trailingSilence < AnalyzedAudio.minimumTrailingSilenceSeconds)
        #expect(audio.verdict(speed: 1) == .cut)
        #expect(audio.verdict(speed: 1.5) == .whole)
        #expect(audio.verdict(speed: 0.5) == .cut)
        #expect(!audio.endsLikeAWholeAnswer(speed: 1))
        #expect(audio.endsLikeAWholeAnswer(speed: 1.5))
    }

    @Test func anAnswerThatStopsInTheMiddleOfSpeechWasCut() async throws {
        // 8.4 s in, inside the first sentence; and a byte later, inside a frame.
        for cut in [350 * Fixture.frameLength, 350 * Fixture.frameLength + 1] {
            let audio = try await analyze(Data(Fixture.mp3.prefix(cut)))
            #expect(audio.decodeError == nil)
            #expect(audio.trailingSilence < AnalyzedAudio.minimumTrailingSilenceSeconds)
            #expect(audio.verdict(speed: 1) == .cut)
            // What is kept is decided by the salvage, which keeps nothing here.
            #expect(audio.salvage() == nil)
        }
    }

    /// Cut early in the padding after the last sentence: every sentence is there, but the
    /// link cut the answer all the same. What the salvage keeps is its own rule: the last
    /// sentence's end is not sure after 0.24 s of silence, so that sentence is asked again.
    @Test func anAnswerCutEarlyInItsTrailingSilenceWasCut() async throws {
        let whole = try await analyze(Fixture.mp3)
        let silenceStart = whole.duration - whole.trailingSilence
        let kept = Int(((silenceStart + 0.24) / 0.024).rounded(.down))
        let audio = try await analyze(frames(kept))
        #expect(audio.trailingSilence < AnalyzedAudio.minimumTrailingSilenceSeconds)
        #expect(audio.verdict(speed: 1) == .cut)
        #expect(audio.salvage()?.lastConfirmedEntry == 0)
    }

    /// Cut 0.3 s into the pause between the two sentences: the second sentence never
    /// arrived.
    @Test func anAnswerCutEarlyInAPauseBetweenSentencesWasCut() async throws {
        let whole = try await analyze(Fixture.mp3)
        let pause = try #require(whole.silences.dropFirst().dropLast().max { $0.duration < $1.duration })
        #expect(pause.duration > 0.6)
        let audio = try await analyze(frames(Int(((pause.start + 0.3) / 0.024).rounded(.down))))
        #expect(audio.decodeError == nil)
        #expect(audio.verdict(speed: 1) == .cut)
    }

    @Test func anAnswerThatStopsBeingDecodableWasCutWhateverItEndsIn() async throws {
        // Four undecodable frames in a row, 9.6 s in (after the first read of the
        // analysis, which a decode error costs): the decoder gives up. The bytes after
        // them, the trailing silence included, are not audio any more.
        var bytes = Fixture.mp3
        for frame in 400..<404 {
            let start = frame * Fixture.frameLength
            bytes.replaceSubrange((start + 4)..<(start + Fixture.frameLength), with: Data(repeating: 0xFF, count: Fixture.frameLength - 4))
        }
        let audio = try await analyze(bytes)
        #expect(audio.decodeError != nil)
        #expect(!audio.endsLikeAWholeAnswer(speed: 1))
        #expect(audio.verdict(speed: 1) == .cut)
    }

    /// Under half a second of speech that stops without the trailing silence is a cut
    /// answer, not a short one: it is asked again from this voice, not handed to another.
    @Test func aShortAnswerWithoutItsTrailingSilenceWasCut() async throws {
        let audio = try await analyze(frames(20))
        #expect(audio.isSilentOrTooShort)
        #expect(audio.verdict(speed: 1) == .cut)
    }

    @Test func silenceAndBytesThatAreNotAudioAreSilentWhateverTheyEndIn() async throws {
        // 2.4 s of the digital silence the response ends with: it ends in a long silence,
        // and there is nothing in it.
        let silentFrames = Fixture.mp3.suffix(20 * Fixture.frameLength)
        let silent = try await analyze(Data((0..<5).flatMap { _ in silentFrames }))
        #expect(silent.endsLikeAWholeAnswer(speed: 1))
        #expect(silent.verdict(speed: 1) == .silentOrTooShort)
        // 0.24 s of it, shorter than any whole answer's padding.
        let briefSilence = try await analyze(Data(silentFrames.prefix(10 * Fixture.frameLength)))
        #expect(!briefSilence.endsLikeAWholeAnswer(speed: 1))
        #expect(briefSilence.verdict(speed: 1) == .silentOrTooShort)

        let garbage = try await analyze(noise(count: 5_000))
        #expect(garbage.decodeError == .notMP3)
        #expect(garbage.verdict(speed: 1) == .silentOrTooShort)
        #expect(try await analyze(Data()).verdict(speed: 1) == .silentOrTooShort)
    }

    /// The threshold against the responses of spike a, where they are on this machine:
    /// every whole one ends in more than the threshold, with a margin of 0.1 s.
    @Test(.enabled(if: SpikeAudio.isAvailable, "the spike audio is not on this machine"), arguments: SpikeAudio.names)
    func everyWholeSpikeAnswerIsJudgedWhole(name: String) async throws {
        let audio = try await PieceAnalyzer.analyze(bytes: GrowingBytes(try SpikeAudio.mp3(name), ended: true), sentences: [])
        if name == "B_punctuation_run1" {
            // "……！？": 0.456 s with nothing above -50 dBFS.
            #expect(audio.verdict(speed: 1) == .silentOrTooShort)
        } else {
            #expect(audio.trailingSilence >= AnalyzedAudio.minimumTrailingSilenceSeconds + 0.1)
            #expect(audio.verdict(speed: 1) == .whole)
        }
    }
}
