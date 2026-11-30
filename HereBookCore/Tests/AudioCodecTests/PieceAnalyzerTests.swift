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
        try await PieceAnalyzer.analyze(bytes: GrowingBytes(mp3, ended: true), sentences: sentences)
    }

    // MARK: - A whole response

    @Test func aWholeResponseGetsItsTiming() async throws {
        let audio = try await analyze(Fixture.mp3)
        #expect(audio.decodeError == nil)
        #expect(audio.sampleCount == Fixture.reference.count)
        #expect(audio.frames.frameCount == Fixture.frameCount)
        #expect(audio.frames.byteCount == Fixture.mp3.count)
        #expect(!audio.isSilentOrTooShort)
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
        #expect(fast.verdict(speed: fast.speed) == .whole)
        let entries = { (audio: AnalyzedAudio) in (audio.wholeTiming().sentenceOffsets ?? []).filter(\.isEntryPoint).count }
        #expect(entries(fast) >= entries(normal))
        // A speed that is not a speed counts as 1.
        let odd = try await PieceAnalyzer.analyze(
            bytes: GrowingBytes(Fixture.mp3, ended: true), sentences: Self.sentences, speed: .nan)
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

    // MARK: - The verdict

    @Test func audioWithNothingAudibleIsUnusable() async throws {
        // 2.4 s of the digital silence the response ends with.
        let silentFrames = Fixture.mp3.suffix(20 * Fixture.frameLength)
        let silent = Data((0..<5).flatMap { _ in silentFrames })
        let audio = try await analyze(silent)
        #expect(audio.duration == 2.4)
        #expect(audio.isSilentOrTooShort)
        #expect(audio.speechLevelDBFS == nil)
        #expect(audio.salvage() == nil)
    }

    @Test func audioUnderHalfASecondIsUnusable() async throws {
        // 0.48 s, most of it speech.
        let short = try await analyze(Data(Fixture.mp3.prefix(20 * Fixture.frameLength)))
        #expect(short.peak > 0.05)
        #expect(short.isSilentOrTooShort)
        // 0.6 s of the same is long enough.
        #expect(!(try await analyze(Data(Fixture.mp3.prefix(25 * Fixture.frameLength)))).isSilentOrTooShort)
    }

    @Test func bytesThatAreNotAudioAreUnusableAndNamed() async throws {
        let garbage = try await analyze(noise(count: 5_000))
        #expect(garbage.decodeError == .notMP3)
        #expect(garbage.sampleCount == 0)
        #expect(garbage.isSilentOrTooShort)
        #expect(garbage.salvage() == nil)
        #expect(garbage.wholeTiming().duration == 0)

        let nothing = try await analyze(Data())
        #expect(nothing.decodeError == nil)
        #expect(nothing.isSilentOrTooShort)
    }

    // MARK: - A response that was cut

    @Test func aCutResponseIsKeptUpToTheLastSentenceThatEnded() async throws {
        let sentences = alignmentSentences(for: Self.tripleText)
        #expect(sentences.count == 6)
        // Cut nine seconds into the second copy, in the middle of a frame.
        let received = Data(Self.tripleMP3.prefix(151_000))
        let audio = try await analyze(received, sentences: sentences)
        let cut = try #require(audio.salvage())

        // The first copy's two sentences ended; the third sentence had not.
        #expect(cut.lastConfirmedEntry == 1)
        #expect(cut.timing.sentenceOffsets?.count == 2)
        // The same places as in the alignment of the whole stream.
        let whole = try await analyze(Self.tripleMP3, sentences: sentences).wholeTiming()
        #expect(cut.timing.sentenceOffsets?.map(\.time) == whole.sentenceOffsets?.prefix(2).map(\.time))
        #expect(cut.timing.sentenceOffsets?.allSatisfy(\.isEntryPoint) == true)
        #expect(cut.timing.speechStart == whole.speechStart)
        #expect(whole.speechStart.map { abs($0 - 0.13) < 0.011 } == true)

        // The cut is a frame boundary inside the silence between the copies (the first
        // one's trailing silence and the second one's lead-in), at or before the point
        // the third sentence would be entered at.
        let silenceStart = Self.fixtureSeconds - 0.616
        let voiceAgain = Self.fixtureSeconds + 0.13
        #expect(cut.byteCount % Fixture.frameLength == 0)
        #expect(cut.byteCount <= received.count)
        #expect(cut.timing.speechEnd.map { abs($0 - silenceStart) < 0.011 } == true)
        #expect(cut.timing.duration > silenceStart && cut.timing.duration <= voiceAgain - 0.05)
        #expect(cut.timing.duration > voiceAgain - 0.05 - 0.024)
        // What arithmetic expects for Azure's format is what the frame headers say.
        #expect(cut.byteCount == MP3StreamFormat.azureDefault.byteCount(keepingSeconds: cut.timing.duration))
        #expect(MP3StreamFormat.azureDefault.duration(ofBytes: cut.byteCount) == cut.timing.duration)

        // The kept file is what the timing says it is.
        let kept = try streamDecode(received.prefix(cut.byteCount), blockSize: 4_096)
        #expect(CanonicalAudio.seconds(forSamples: kept.count) == cut.timing.duration)
        #expect(cut.timing.speechLevelDBFS == SpeechLevelMeter.level(of: kept))
        #expect(kept.suffix(CanonicalAudio.sampleCount(forSeconds: cut.timing.duration - silenceStart - 0.02)).allSatisfy { abs($0) < 0.003 })
    }

    @Test func theCutFeedsSalvageAndTheSink() async throws {
        let text = Self.tripleText
        let ttsSentences = TTSTextPipeline().prepare(SentenceSplitter().sentences(in: text), in: text)
        let planner = PiecePlanner(sentences: ttsSentences, requestSize: 1_000)
        let piece = try #require(planner.plan(hole: 0..<ttsSentences.count).first)
        let sentences = AlignmentSentence.spoken(in: piece, of: ttsSentences)
        #expect(sentences == alignmentSentences(for: text))
        #expect(sentences.count == piece.sentences.count)

        // Cut in the fifth sentence: four are kept, the rest is asked for again.
        let audio = try await analyze(Data(Self.tripleMP3.prefix(2 * Fixture.mp3.count + 30_000)), sentences: sentences)
        let cut = try #require(audio.salvage())
        let salvage = planner.salvage(piece, lastConfirmedEntry: cut.lastConfirmedEntry)
        let kept = try #require(salvage.kept)
        #expect(kept.sentences.count == 4)
        #expect(salvage.lost?.sentences.count == 2)

        let salvaged = SalvagedAudio(kept: kept, byteCount: cut.byteCount, timing: cut.timing)
        let planned = StoredPiece(
            bookID: "book", chapterIndex: 0, utf16Range: piece.utf16Range, sentences: piece.sentences,
            fingerprint: VoiceFingerprint(serviceFamily: "azure", voice: "zh-CN-XiaoxiaoMultilingualNeural", outputFormat: "audio-24khz-48kbitrate-mono-mp3"), duration: 0, byteCount: 0, createdAt: Date(timeIntervalSince1970: 0))
        let stored = PieceRecord(piece: planned, fileName: "a.mp3", state: .partial).salvaged(salvaged).piece
        // The offsets fit the kept sentences, so the record keeps them.
        #expect(stored.sentenceOffsets?.count == 4)
        #expect(stored.sentenceOffsets?.allSatisfy(\.isEntryPoint) == true)
        #expect(stored.duration == cut.timing.duration)
        #expect(stored.byteCount == cut.byteCount)
    }

    @Test func aLeftoverThatIsInFactWholeIsKeptWhole() async throws {
        // A process killed after the last byte: the file is analyzed as a cut response.
        let audio = try await analyze(Fixture.mp3)
        let cut = try #require(audio.salvage())
        #expect(cut.lastConfirmedEntry == 1)
        #expect(cut.byteCount == Fixture.mp3.count)
        let whole = audio.wholeTiming()
        #expect(cut.timing.duration == whole.duration)
        #expect(cut.timing.speechStart == whole.speechStart)
        #expect(cut.timing.speechEnd == whole.speechEnd)
        #expect(cut.timing.speechLevelDBFS == whole.speechLevelDBFS)
        #expect(cut.timing.sentenceOffsets?.map(\.time) == whole.sentenceOffsets?.map(\.time))
        #expect(cut.timing.sentenceOffsets?.allSatisfy(\.isEntryPoint) == true)
    }

    @Test func aLeftoverCutInsideAFrameIsKeptToItsLastWholeFrame() async throws {
        // The last sentence ended and 0.47 s of the trailing silence arrived, plus 50 bytes.
        let frames = Fixture.frameCount - 6
        let audio = try await analyze(Data(Fixture.mp3.prefix(frames * Fixture.frameLength + 50)))
        let cut = try #require(audio.salvage())
        #expect(cut.lastConfirmedEntry == 1)
        #expect(cut.byteCount == frames * Fixture.frameLength)
        #expect(cut.timing.duration == Double(frames) * 0.024)
    }

    /// 0.21 s and 0.30 s of the trailing silence: more than the 120 ms audio may be
    /// entered at, and no more than the voice pauses at a comma (it reaches 0.30 s on real
    /// audio). The last sentence may have been cut in its middle, so it is asked for
    /// again; the first one is kept.
    @Test(arguments: [17, 13])
    func aLeftoverEndingInACommaLengthPauseDoesNotConfirmItsLastSentence(framesMissing: Int) async throws {
        let frames = Fixture.frameCount - framesMissing
        let audio = try await analyze(Data(Fixture.mp3.prefix(frames * Fixture.frameLength)))
        let tail = try #require(audio.silences.last)
        #expect(tail.endSample == audio.sampleCount && tail.duration > 0.2 && tail.duration < 0.31)
        let cut = try #require(audio.salvage())
        #expect(cut.lastConfirmedEntry == 0)
        #expect(cut.byteCount < frames * Fixture.frameLength)
    }

    @Test func bytesThatStopBeingAudioAreCutInsideTheLastSilenceBeforeThem() async throws {
        // A whole response, and behind it frames that cannot be decoded (their headers are
        // intact, the rest is overwritten): a damaged file. The damage starts 4 s on, in a
        // later read than the response's end.
        var damaged = Self.tripleMP3
        for frame in 840..<846 {
            let start = frame * Fixture.frameLength
            damaged.replaceSubrange((start + 4)..<(start + Fixture.frameLength), with: Data(repeating: 0xFF, count: Fixture.frameLength - 4))
        }
        let audio = try await analyze(damaged)
        guard case .decoderFailed = audio.decodeError else {
            Issue.record("expected a decode error, got \(String(describing: audio.decodeError))")
            return
        }
        // The audio in front of the read that failed: the response and a little more.
        #expect(audio.duration >= Self.fixtureSeconds && audio.duration < Self.fixtureSeconds + 4)
        #expect(audio.frames.seconds(ofFrames: audio.frames.frameCount) > audio.duration)

        // Both sentences are kept, and the file is cut where the timing says: not at the
        // end of the frames that were found, which reaches into the damage.
        let cut = try #require(audio.salvage())
        #expect(cut.lastConfirmedEntry == 1)
        #expect(cut.byteCount < audio.frames.byteCount)
        #expect(MP3StreamFormat.azureDefault.duration(ofBytes: cut.byteCount) == cut.timing.duration)
        #expect(cut.timing.duration <= audio.duration)
        #expect(cut.timing.speechEnd.map { $0 < cut.timing.duration } == true)
    }

    @Test func aResponseCutInItsFirstSentenceKeepsNothing() async throws {
        let audio = try await analyze(Data(Fixture.mp3.prefix(40_000)))
        #expect(!audio.isSilentOrTooShort)
        #expect(audio.salvage() == nil)
    }

    @Test func aResponseCutInThePauseAfterASentenceKeepsItOnlyOnceThePauseIsClear() async throws {
        let whole = try await analyze(Fixture.mp3)
        let pause = try #require(whole.silences.dropFirst().dropLast().max { $0.duration < $1.duration })
        func received(secondsIntoPause: Double) -> Data {
            Data(Fixture.mp3.prefix(MP3StreamFormat.azureDefault.byteCount(keepingSeconds: pause.start + secondsIntoPause)))
        }
        // 100 ms of silence may be a comma.
        #expect(try await analyze(received(secondsIntoPause: 0.10)).salvage() == nil)
        // Half a second is the end of a sentence: the first one is kept, with all that came.
        let late = received(secondsIntoPause: 0.50)
        let cut = try #require(try await analyze(late).salvage())
        #expect(cut.lastConfirmedEntry == 0)
        #expect(cut.byteCount == late.count)
    }

    @Test func theCutIsNeverTakenBeforeTheSilenceHasBegun() throws {
        // A map of 72 ms frames (MPEG-2.5 at 8 kHz), as wide as a short silence.
        let header = try #require(MP3FrameHeader(0xFF, 0xE3, 0x18, 0xC4))
        var frames = MP3FrameMap()
        for index in 0..<200 {
            frames.append(MP3Framer.Frame(index: index, byteOffset: index * 72, header: header, bytes: Data(count: 72)))
        }
        let audio = AnalyzedAudio(pass: PCMAnalysisPass(), sentences: [], frames: frames)
        func placement(start: Double, seconds: Double) -> SentenceAlignment.Placement {
            SentenceAlignment.Placement(
                silence: SilenceRun(
                    startSample: CanonicalAudio.sampleCount(forSeconds: start),
                    sampleCount: CanonicalAudio.sampleCount(forSeconds: seconds), depthDBFS: -90),
                certainty: 1)
        }
        // Entered at 6.34 s; the frame boundary before that is 6.336 s, inside the silence.
        #expect(audio.frameCount(keptBefore: placement(start: 6.26, seconds: 0.13)) == 88)
        // Entered at 6.33 s; the boundary before that is 6.264 s, 4 ms into the silence:
        // too close to its start to be sure nothing is clipped.
        #expect(audio.frameCount(keptBefore: placement(start: 6.26, seconds: 0.12)) == nil)
    }

    // MARK: - The byte source

    @Test func aRemovedPieceFailsTheAnalysis() async throws {
        let bytes = GrowingBytes(Fixture.mp3.prefix(10_000))
        let analysis = Task { try await PieceAnalyzer.analyze(bytes: bytes, sentences: Self.sentences) }
        #expect(await eventually { await bytes.waitingReaders == 1 })
        await bytes.remove()
        await #expect(throws: PieceReadError.removed) { try await analysis.value }
    }

    @Test func cancelingTheAnalysisEndsItsWaitForBytes() async throws {
        let bytes = GrowingBytes(Fixture.mp3.prefix(10_000))
        let analysis = Task { try await PieceAnalyzer.analyze(bytes: bytes, sentences: Self.sentences) }
        #expect(await eventually { await bytes.waitingReaders == 1 })
        analysis.cancel()
        await #expect(throws: CancellationError.self) { try await analysis.value }
    }
}

/// The verdict on the two edge responses of spike a.
@Suite(.enabled(if: SpikeAudio.isAvailable, "the spike audio is not on this machine"))
struct SpikeAudioVerdicts {
    @Test func theSilentAnswerToPunctuationIsUnusable() async throws {
        let audio = try await PieceAnalyzer.analyze(
            bytes: GrowingBytes(try SpikeAudio.mp3("B_punctuation_run1"), ended: true),
            sentences: [AlignmentSentence(characterCount: 4)])
        // 0.456 s, peak -61.7 dBFS (docs/spikes/azure-measurements.md).
        #expect(abs(audio.duration - 0.456) < 1e-9)
        #expect(audio.peak < 0.001)
        #expect(audio.isSilentOrTooShort)
        #expect(audio.salvage() == nil)
    }

    @Test func oneSpokenCharacterIsUsable() async throws {
        let audio = try await PieceAnalyzer.analyze(
            bytes: GrowingBytes(try SpikeAudio.mp3("B_single_run1"), ended: true),
            sentences: [AlignmentSentence(ttsText: "好")])
        #expect(abs(audio.duration - 1.872) < 1e-9)
        #expect(!audio.isSilentOrTooShort)
        let timing = audio.wholeTiming()
        #expect(timing.sentenceOffsets == [StoredPiece.SentenceOffset(time: 0, confidence: 1)])
        // 0.10 s of lead-in and 1.30 s of trailing silence were measured.
        #expect(abs(audio.leadSilence - 0.10) < 0.05)
        #expect(abs(audio.trailingSilence - 1.30) < 0.05)
        // Whole, it is also kept whole when it comes back as a leftover.
        #expect(audio.salvage()?.byteCount == 11_232)
    }
}
