import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSPlanning
@testable import AudioCodec

/// The analysis as `Listening` uses it: from the bytes of a response to its timing, its
/// verdict, and what to keep of it when it was cut.
@Suite struct PieceAnalyzerTests {
    /// The fixture's two sentences: 68 and 12 characters.
    static let sentences = alignmentSentences(for: Fixture.text)

    /// Three responses in a row are one valid stream of six sentences: every copy starts
    /// with a frame that leans on nothing before it.
    static let tripleMP3 = Fixture.mp3 + Fixture.mp3 + Fixture.mp3
    static let tripleText = [Fixture.text, Fixture.text, Fixture.text].joined(separator: "\n")
    static let fixtureSeconds = 16.176

    private func analyze(_ mp3: Data, sentences: [AlignmentSentence] = sentences) async throws -> AnalyzedAudio {
        try await PieceAnalyzer(bytes: GrowingBytes(mp3, ended: true), sentences: sentences).analyze()
    }

    // MARK: - A whole response

    @Test func aWholeResponseGetsItsTiming() async throws {
        let audio = try await analyze(Fixture.mp3)
        #expect(audio.decodeError == nil)
        #expect(audio.sampleCount == Fixture.reference.count)
        #expect(audio.frames.frameCount == Fixture.frameCount)
        #expect(audio.frames.byteCount == Fixture.mp3.count)
        #expect(audio.strayByteCount == 0)
        #expect(audio.check == .valid)
        // The figures of docs/spikes/azure-measurements.md for this response.
        #expect(abs(audio.leadSilence - 0.13) < 0.011)
        #expect(abs(audio.trailingSilence - 0.62) < 0.011)

        let timing = audio.wholeTiming()
        #expect(timing.duration == Self.fixtureSeconds)
        #expect(timing.speechLevelDBFS == SpeechLevelMeter.level(of: Fixture.reference))
        #expect(timing.speechStart == audio.leadSilence)
        #expect(abs(timing.speechEnd! - (Self.fixtureSeconds - audio.trailingSilence)) < 1e-9)
        let offsets = try #require(timing.sentenceOffsets)
        #expect(offsets.count == 2)
        #expect(offsets[0] == StoredPiece.SentenceOffset(time: 0, confidence: 1))
        // The second sentence is entered in the one long pause of the response, 50 ms
        // before the voice sets in again.
        let pause = try #require(audio.silences.dropFirst().dropLast().max { $0.duration < $1.duration })
        #expect(pause.duration > 0.5)
        #expect(abs(offsets[1].time - (pause.end - 0.05)) < 1e-9)
        #expect(offsets[1].isEntryPoint)
        // The audio there is silent: nothing is clipped by entering.
        let entry = CanonicalAudio.sampleCount(forSeconds: offsets[1].time)
        #expect(Fixture.reference[(entry - 1_200)..<(entry + 240)].allSatisfy { abs($0) < 0.003 })
    }

    /// design-2 §1.7: the speed the audio was made at reaches the aligner; 1× audio
    /// analyzed as 1× is what it always was.
    @Test func theSpeedOfTheAudioReachesTheAnalysis() async throws {
        let normal = try await analyze(Fixture.mp3)
        #expect(normal.speed == 1)
        let fast = try await PieceAnalyzer(
            bytes: GrowingBytes(Fixture.mp3, ended: true), sentences: Self.sentences, speed: 1.5
        ).analyze()
        #expect(fast.speed == 1.5)
        // The same samples; only the pause thresholds differ (lower), so a whole answer stays
        // whole and keeps at least the entry points it had.
        #expect(fast.sampleCount == normal.sampleCount)
        #expect(fast.check == .valid)
        let entries = { (audio: AnalyzedAudio) in (audio.wholeTiming().sentenceOffsets ?? []).filter(\.isEntryPoint).count }
        #expect(entries(fast) >= entries(normal))
        // A speed that is not a speed counts as 1.
        let odd = try await PieceAnalyzer(
            bytes: GrowingBytes(Fixture.mp3, ended: true), sentences: Self.sentences, speed: .nan).analyze()
        #expect(odd.speed == 1)
    }

    @Test func theAnalysisFollowsAResponseAndEndsWhenItsBytesEnd() async throws {
        let bytes = GrowingBytes()
        let analyzer = PieceAnalyzer(bytes: bytes, sentences: Self.sentences)
        let analysis = Task { try await analyzer.analyze() }

        // Nothing has arrived: every start is an estimate.
        #expect(await analyzer.provisionalOffsets().map(\.isEntryPoint) == [true, false])

        // Fourteen seconds have: the pause after the first sentence is in them.
        await bytes.append(Fixture.mp3.prefix(84_000))
        #expect(await eventually { await analyzer.provisionalOffsets()[1].isEntryPoint })
        let provisional = await analyzer.provisionalOffsets()

        await bytes.append(Fixture.mp3.suffix(from: 84_000))
        #expect(await eventually { await bytes.waitingReaders == 1 })
        // The sink is sealed: the bytes end, the row is still partial, the analysis returns.
        await bytes.end()
        let timing = try await analysis.value.wholeTiming()
        #expect(timing == (try await analyze(Fixture.mp3)).wholeTiming())
        #expect(timing.sentenceOffsets?[1].time == provisional[1].time)
    }

    // MARK: - The format check (decision 81)

    /// Silence is audio: whole frames from the first byte to the last. Nothing in it is
    /// measured against a threshold, and nothing about it makes the answer a loss.
    @Test func silenceIsValidAudio() async throws {
        // 2.4 s of the digital silence the response ends with.
        let silentFrames = Fixture.mp3.suffix(20 * Fixture.frameLength)
        let silent = Data((0..<5).flatMap { _ in silentFrames })
        let audio = try await analyze(silent)
        #expect(audio.duration == 2.4)
        #expect(audio.check == .valid)
        #expect(audio.speechLevelDBFS == nil)
    }

    /// "嗯。" must play: one frame of 24 ms is an answer, as are 20 (0.48 s, under the
    /// half second a measurement once required).
    @Test(arguments: [1, 2, 20])
    func aVeryShortAnswerIsValidAudio(frames: Int) async throws {
        let audio = try await analyze(Data(Fixture.mp3.prefix(frames * Fixture.frameLength)))
        #expect(audio.frames.frameCount == frames)
        #expect(audio.check == .valid)
        let timing = audio.wholeTiming()
        #expect(abs(timing.duration - Double(frames) * 0.024) < 1e-9)
        #expect(timing.sentenceOffsets?.first == StoredPiece.SentenceOffset(time: 0, confidence: 1))
    }

    @Test func anEmptyBodyOrBytesThatAreNotMP3HaveNoFrames() async throws {
        let garbage = try await analyze(noise(count: 5_000))
        #expect(garbage.decodeError == .notMP3)
        #expect(garbage.sampleCount == 0)
        #expect(garbage.check == .noFrames)
        #expect(garbage.wholeTiming().duration == 0)

        let nothing = try await analyze(Data())
        #expect(nothing.decodeError == nil)
        #expect(nothing.check == .noFrames)
    }

    /// A frame cut off at the end, or bytes between frames, are not whole frames: at a clean
    /// end of the transfer that is the provider's error, never a matter of degree.
    @Test func bytesOutsideTheFramesAreStray() async throws {
        for extra in [1, 3, 4, 100, Fixture.frameLength - 1] {
            let cut = try await analyze(Data(Fixture.mp3.prefix(300 * Fixture.frameLength + extra)))
            #expect(cut.decodeError == nil)
            #expect(cut.frames.frameCount == 300)
            #expect(cut.strayByteCount == extra)
            #expect(cut.check == .strayBytes)
        }
        var spliced = Data(Fixture.mp3.prefix(300 * Fixture.frameLength))
        spliced.append(Data(repeating: 0x55, count: 37))
        spliced.append(Fixture.mp3.suffix(from: 300 * Fixture.frameLength))
        let damaged = try await analyze(spliced)
        #expect(damaged.frames.frameCount == Fixture.frameCount)
        #expect(damaged.strayByteCount == 37)
        #expect(damaged.check == .strayBytes)
    }

    /// An ID3v2 tag in front of the first frame is part of the format, not stray data.
    @Test func aTagInFrontOfTheFramesIsPartOfTheFormat() async throws {
        let tag = Data("ID3".utf8) + Data([4, 0, 0, 0, 0, 0, 10]) + Data(repeating: 0, count: 10)
        let audio = try await analyze(tag + Fixture.mp3)
        #expect(audio.frames.frameCount == Fixture.frameCount)
        #expect(audio.strayByteCount == 0)
        #expect(audio.check == .valid)
    }

    /// Four undecodable frames in a row: the decoder gives up, and the bytes are not audio
    /// to their end. Fewer pass with silence in their place (24 ms each) and keep the
    /// answer valid: the frames are whole, and a gap of silence harms nothing.
    @Test func framesTheDecoderRefusesAreUndecodable() async throws {
        func damaged(_ frames: Range<Int>) -> Data {
            var bytes = Fixture.mp3
            for frame in frames {
                let start = frame * Fixture.frameLength
                bytes.replaceSubrange(
                    (start + 4)..<(start + Fixture.frameLength), with: Data(repeating: 0xFF, count: Fixture.frameLength - 4))
            }
            return bytes
        }
        let refused = try await analyze(damaged(400..<404))
        #expect(refused.decodeError != nil)
        #expect(refused.check == .undecodable)
        let passed = try await analyze(damaged(400..<401))
        #expect(passed.decodeError == nil)
        #expect(passed.sampleCount == Fixture.reference.count)
        #expect(passed.check == .valid)
    }

    // MARK: - A response still arriving

    /// While a response arrives its audio is entered only at the ends the alignment
    /// confirms (PLAN 6.4 rule 3); nothing of it is kept if its transfer breaks.
    @Test func whileAResponseArrivesItsConfirmedEndsAreThoseOfTheWholeAlignment() async throws {
        let sentences = alignmentSentences(for: Self.tripleText)
        #expect(sentences.count == 6)
        // Nine seconds into the second copy, in the middle of a frame.
        let audio = try await analyze(Data(Self.tripleMP3.prefix(151_000)), sentences: sentences)

        // The first copy's two sentences ended; the third sentence had not.
        #expect(audio.lastConfirmedSentence == 1)
        // The same places as in the alignment of the whole stream.
        let provisional = audio.provisionalOffsets()
        let whole = try await analyze(Self.tripleMP3, sentences: sentences).wholeTiming()
        #expect(provisional.prefix(2).map(\.time) == whole.sentenceOffsets?.prefix(2).map(\.time))
        #expect(provisional.prefix(2).allSatisfy { $0.isEntryPoint })
        #expect(whole.speechStart.map { abs($0 - 0.13) < 0.011 } == true)
    }

    @Test func whileAResponseArrivesAPauseIsAnEndOnlyOnceItIsClear() async throws {
        let whole = try await analyze(Fixture.mp3)
        let pause = try #require(whole.silences.dropFirst().dropLast().max { $0.duration < $1.duration })
        func received(secondsIntoPause: Double) -> Data {
            let format = MP3StreamFormat.azureDefault
            let frames = Int((pause.start + secondsIntoPause) / format.frameDuration)
            return Data(Fixture.mp3.prefix(frames * format.bytesPerFrame))
        }
        // In its first sentence, no end has arrived.
        #expect(try await analyze(Data(Fixture.mp3.prefix(40_000))).lastConfirmedSentence == nil)
        // 100 ms of silence may be a comma.
        #expect(try await analyze(received(secondsIntoPause: 0.10)).lastConfirmedSentence == nil)
        // Half a second is the end of a sentence.
        #expect(try await analyze(received(secondsIntoPause: 0.50)).lastConfirmedSentence == 0)
    }

    // MARK: - The byte source

    @Test func aRemovedPieceFailsTheAnalysis() async throws {
        let bytes = GrowingBytes(Fixture.mp3.prefix(10_000))
        let analysis = Task { try await PieceAnalyzer(bytes: bytes, sentences: Self.sentences).analyze() }
        #expect(await eventually { await bytes.waitingReaders == 1 })
        await bytes.remove()
        await #expect(throws: PieceReadError.removed) { try await analysis.value }
    }

    /// Decision 81: bytes that end broken end the analysis where they broke, as the
    /// description of what arrived; the renderer that reads the same bytes plays them all.
    @Test func bytesThatEndBrokenAreDescribedUpToWhereTheyBroke() async throws {
        let bytes = GrowingBytes(Fixture.mp3.prefix(10_000))
        let analysis = Task { try await PieceAnalyzer(bytes: bytes, sentences: Self.sentences).analyze() }
        #expect(await eventually { await bytes.waitingReaders == 1 })
        await bytes.breakOff()
        let audio = try await analysis.value
        #expect(audio.frames.byteCount == 10_000 / 144 * 144)
        #expect(audio.frames.frameCount == 10_000 / 144)
        let ended = try await analyze(Data(Fixture.mp3.prefix(10_000)))
        #expect(audio.duration == ended.duration)
        #expect(audio.frames == ended.frames)
    }

    @Test func cancelingTheAnalysisEndsItsWaitForBytes() async throws {
        let bytes = GrowingBytes(Fixture.mp3.prefix(10_000))
        let analysis = Task { try await PieceAnalyzer(bytes: bytes, sentences: Self.sentences).analyze() }
        #expect(await eventually { await bytes.waitingReaders == 1 })
        analysis.cancel()
        await #expect(throws: CancellationError.self) { try await analysis.value }
    }
}

/// The two edge responses of spike a: both are valid audio (decision 81).
@Suite(.enabled(if: SpikeAudio.isAvailable, "the spike audio is not on this machine"))
struct SpikeAudioVerdicts {
    @Test func theSilentAnswerToPunctuationIsValidAudio() async throws {
        let audio = try await PieceAnalyzer(
            bytes: GrowingBytes(try SpikeAudio.mp3("B_punctuation_run1"), ended: true),
            sentences: [AlignmentSentence(characterCount: 4)]).analyze()
        // 0.456 s, peak -61.7 dBFS (docs/spikes/azure-measurements.md).
        #expect(abs(audio.duration - 0.456) < 1e-9)
        #expect(audio.peak < 0.001)
        #expect(audio.check == .valid)
    }

    @Test func oneSpokenCharacterIsValidAudio() async throws {
        let audio = try await PieceAnalyzer(
            bytes: GrowingBytes(try SpikeAudio.mp3("B_single_run1"), ended: true),
            sentences: [AlignmentSentence(ttsText: "好")]).analyze()
        #expect(abs(audio.duration - 1.872) < 1e-9)
        #expect(audio.check == .valid)
        let timing = audio.wholeTiming()
        #expect(timing.sentenceOffsets == [StoredPiece.SentenceOffset(time: 0, confidence: 1)])
        // 0.10 s of lead-in and 1.30 s of trailing silence were measured.
        #expect(abs(audio.leadSilence - 0.10) < 0.05)
        #expect(abs(audio.trailingSilence - 1.30) < 0.05)
    }
}
