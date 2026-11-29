import Foundation
import ListeningContracts
import Testing
import TTSPlanning
@testable import AudioCodec

/// Defects found in review, kept as regression tests. Each test states the behaviour the
/// module promises and failed while the defect was there.

/// A cut response must not take a comma's pause for a sentence end (PLAN 6.7 rule 5: the
/// received part is kept up to its last high-confidence *sentence* boundary). The voice's
/// comma pauses reach 0.30 s on real audio (A_700_run1 and A_1000_run1 each have one).
@Suite struct CommaPauseInACutResponseTests {
    /// Sentence of `characters` characters at the synthetic rate, with one comma pause of
    /// `comma` seconds after `before` seconds of speech, then the long pause.
    static func commaSentence(_ audio: inout SyntheticSpeech, characters: Int, before: Double, comma: Double) -> (commaEnd: Double, end: Double) {
        let speech = Double(characters) * SyntheticSpeech.secondsPerCharacter
        audio.speech(before)
        audio.silence(comma)
        let commaEnd = audio.time
        audio.speech(((speech - before) * 100).rounded() / 100)
        let end = audio.time
        audio.silence(SyntheticSpeech.longPause)
        return (commaEnd, end)
    }

    static func cut(_ audio: SyntheticSpeech, at seconds: Double, sentences: [AlignmentSentence]) -> AnalyzedAudio {
        var pass = PCMAnalysisPass()
        pass.add(Array(audio.samples[..<CanonicalAudio.sampleCount(forSeconds: seconds)]))
        return AnalyzedAudio(pass: pass, sentences: sentences)
    }

    /// 0.40 s is longer than any comma pause measured; it is not sure all the same.
    @Test(arguments: [0.30, 0.35, 0.40])
    func aCommaInTheFirstSentenceIsNotTakenForItsEnd(comma: Double) {
        var audio = SyntheticSpeech()
        audio.silence(0.13)
        // 28 characters (5.04 s of speech), a comma after 1.8 s; 1 s after the comma the
        // response is cut, 2.2 s before the sentence ends.
        let first = Self.commaSentence(&audio, characters: 28, before: 1.8, comma: comma)
        audio.sentence(20)
        audio.sentence(20)
        let sentences = [AlignmentSentence(characterCount: 28)] + audio.sentences
        let analyzed = Self.cut(audio, at: first.commaEnd + 1.0, sentences: sentences)
        #expect(first.end > analyzed.duration + 2)
        // Nothing has ended: nothing may be kept, and the second sentence is no entry point.
        #expect(analyzed.lastConfirmedSentence == nil)
        #expect(!analyzed.provisionalOffsets()[1].isEntryPoint)
    }

    @Test(arguments: [0.30, 0.35, 0.40])
    func aCommaInTheSecondSentenceIsNotTakenForItsEnd(comma: Double) {
        var audio = SyntheticSpeech()
        audio.silence(0.13)
        audio.sentence(20)
        let second = Self.commaSentence(&audio, characters: 28, before: 1.8, comma: comma)
        audio.sentence(20)
        let sentences = [audio.sentences[0], AlignmentSentence(characterCount: 28), audio.sentences[1]]
        let analyzed = Self.cut(audio, at: second.commaEnd + 1.0, sentences: sentences)
        #expect(second.end > analyzed.duration + 2)
        // Only the first sentence has ended.
        #expect(analyzed.lastConfirmedSentence == 0)
        #expect(!analyzed.provisionalOffsets()[2].isEntryPoint)
    }

    /// As on real speech (`CommaPauseInARealCutTests`): the first sentence has a short
    /// comma pause of its own and ends with a long pause that arrived; the cut comes after
    /// a 0.30 s comma in the second. The commas must not set the measure of a sentence end:
    /// the first sentence is kept to its real end, not to its comma.
    @Test func aCommaAfterARealEndDoesNotMoveThatEnd() {
        var audio = SyntheticSpeech()
        audio.silence(0.13)
        let first = Self.commaSentence(&audio, characters: 20, before: 1.8, comma: 0.23)
        let second = Self.commaSentence(&audio, characters: 28, before: 1.8, comma: 0.30)
        audio.sentence(20)
        let sentences = [AlignmentSentence(characterCount: 20), AlignmentSentence(characterCount: 28), audio.sentences[0]]
        let analyzed = Self.cut(audio, at: second.commaEnd + 0.5, sentences: sentences)
        #expect(analyzed.lastConfirmedSentence == 0)
        let placement = analyzed.alignment(isComplete: false).placements[0]
        #expect(placement.map { abs($0.silence.start - first.end) < 1e-9 } == true)
        #expect(!analyzed.provisionalOffsets()[2].isEntryPoint)
    }
}

/// The same on real speech: a piece that begins at sentence 17 or 18 of A_700_run1 (the
/// response's own frames from 0.13 s before that sentence's first sound), cut 0.5 s after
/// the 0.30 s comma pause inside sentence 18, run through `PieceAnalyzer` as `Listening`
/// will. Sentence 18 really ends 2.0 s after that cut.
@Suite(.enabled(if: SpikeAudio.isAvailable, "the spike audio is not on this machine"))
struct CommaPauseInARealCutTests {
    static let name = "A_700_run1"

    /// The piece's bytes, its sentences, and where its sentences really end (seconds on the
    /// piece's own timeline, from the whole response's alignment).
    static func piece(from first: Int) async throws -> (bytes: Data, sentences: [AlignmentSentence], ends: [TimeInterval]) {
        let sentences = alignmentSentences(for: try SpikeAudio.text(name))
        let mp3 = try SpikeAudio.mp3(name)
        let whole = try await PieceAnalyzer.analyze(bytes: GrowingBytes(mp3, ended: true), sentences: sentences)
        let placements = whole.alignment(isComplete: true).placements.map { $0! }
        let comma = try #require(whole.silences.first { abs($0.start - 115.96) < 0.006 && abs($0.duration - 0.30) < 0.006 })
        let startFrame = (placements[first - 1].silence.endSample - 3_120) / 576
        let endFrame = (comma.endSample + 12_000) / 576
        let bytes = mp3.subdata(in: (startFrame * 144)..<(endFrame * 144))
        let ends = placements[first...].map { Double($0.silence.startSample - startFrame * 576) / 24_000 }
        return (bytes, Array(sentences[first...]), ends)
    }

    @Test func aPieceCutInItsFirstSentenceAfterACommaKeepsNothing() async throws {
        let piece = try await Self.piece(from: 18)
        let audio = try await PieceAnalyzer.analyze(bytes: GrowingBytes(piece.bytes, ended: true), sentences: piece.sentences)
        #expect(piece.ends[0] > audio.duration + 1.5)
        let cut = audio.salvage()
        // Sentence 18 had not ended: keeping it stores half a sentence as a whole one, and
        // the retry starts at sentence 19, so the rest of it is never bought again.
        #expect(cut == nil, "kept \(cut.map { $0.lastConfirmedEntry + 1 } ?? 0) sentence(s), file cut at \(cut.map { String(format: "%.2f", $0.timing.duration) } ?? "-") s; sentence 0 really ends at \(String(format: "%.2f", piece.ends[0])) s")
    }

    @Test func aPieceCutInItsSecondSentenceAfterACommaKeepsTheFirstWhole() async throws {
        let piece = try await Self.piece(from: 17)
        let audio = try await PieceAnalyzer.analyze(bytes: GrowingBytes(piece.bytes, ended: true), sentences: piece.sentences)
        let cut = try #require(audio.salvage())
        // Sentence 17 ended with its 0.69 s pause; sentence 18 had not ended.
        #expect(cut.lastConfirmedEntry == 0)
        // And it is kept to its real end, not to a comma inside it.
        #expect(cut.timing.speechEnd.map { abs($0 - piece.ends[0]) < 0.05 } == true,
                "file cut at \(String(format: "%.2f", cut.timing.duration)) s, speech end \(cut.timing.speechEnd.map { String(format: "%.2f", $0) } ?? "-") s; sentence 0 really ends at \(String(format: "%.2f", piece.ends[0])) s")
    }
}

/// A 200 that stops being decodable part-way through (four undecodable frames in a row):
/// `isSilentOrTooShort` is false. `AnalyzedAudio` sends such a response to `salvage()`,
/// and `wholeTiming()` must not place a sentence in audio that was never decoded either.
@Suite struct DecodeErrorInAWholeResponseTests {
    static let triple = Fixture.mp3 + Fixture.mp3 + Fixture.mp3
    static let sentences = alignmentSentences(for: [Fixture.text, Fixture.text, Fixture.text].joined(separator: "\n"))

    static func damaged(_ data: Data, frames: Range<Int>) -> Data {
        var bytes = data
        for frame in frames {
            let start = frame * Fixture.frameLength
            bytes.replaceSubrange((start + 4)..<(start + Fixture.frameLength), with: Data(repeating: 0xFF, count: Fixture.frameLength - 4))
        }
        return bytes
    }

    @Test func noConfidentOffsetIsGivenForAudioThatWasNotDecoded() async throws {
        let truth = try await PieceAnalyzer.analyze(bytes: GrowingBytes(Self.triple, ended: true), sentences: Self.sentences)
            .wholeTiming().sentenceOffsets!
        // Damage 24 s in, inside the third sentence.
        let audio = try await PieceAnalyzer.analyze(
            bytes: GrowingBytes(Self.damaged(Self.triple, frames: 1_000..<1_004), ended: true), sentences: Self.sentences)
        #expect(audio.decodeError != nil)
        #expect(!audio.isSilentOrTooShort)
        let offsets = try #require(audio.wholeTiming().sentenceOffsets)
        for (index, offset) in offsets.enumerated().dropFirst() where offset.isEntryPoint {
            #expect(abs(offset.time - truth[index].time) < 0.05,
                    "sentence \(index) entered at \(String(format: "%.2f", offset.time)) s with confidence \(String(format: "%.2f", offset.confidence)); it starts at \(String(format: "%.2f", truth[index].time)) s")
        }
        // Salvage keeps the two sentences that ended before the damage, cut in the
        // silence after them.
        let cut = try #require(audio.salvage())
        #expect(cut.lastConfirmedEntry == 1)
        #expect(cut.timing.sentenceOffsets?.map(\.time) == truth.prefix(2).map(\.time))
        #expect(cut.timing.duration > cut.timing.speechEnd! && cut.timing.duration < truth[2].time)
    }

    @Test func theAnalysisReturnsOnlyOnceTheBytesHaveEnded() async throws {
        // PieceAnalyzer's documentation: "returns once the bytes have ended".
        let bytes = GrowingBytes(Self.damaged(Fixture.mp3, frames: 100..<104))
        let analysis = Task { try await PieceAnalyzer.analyze(bytes: bytes, sentences: alignmentSentences(for: Fixture.text)) }
        #expect(await eventually { await bytes.waitingReaders == 1 }, "the analysis returned while the response was still arriving")
        await bytes.end()
        let audio = try await analysis.value
        guard case .decoderFailed = audio.decodeError else {
            Issue.record("expected a decode error, got \(String(describing: audio.decodeError))")
            return
        }
        // Every byte was read once: what came after the error was passed over, not left.
        #expect(await bytes.bytesRead == Fixture.mp3.count)
    }
}

/// `PieceSink`: a leftover "that is in fact whole keeps every sentence, because its last
/// sentence ends in the trailing silence".
@Suite struct WholeLeftoverTests {
    @Test func aWholeLeftoverWithAPauseInItsLastSentenceIsKeptWhole() {
        // Two sentences, the second (8 characters) with a long pause after 70% of it that
        // its text does not announce (a dash, say); 0.65 s of trailing silence.
        var audio = SyntheticSpeech()
        audio.silence(0.13)
        audio.sentence(20)
        audio.sentence(8, innerPauses: 1, declaredInnerPauses: 0, firstPartShare: 0.7)
        let analyzed = audio.analyzed()
        #expect(analyzed.wholeTiming().sentenceOffsets?[1].isEntryPoint == true)
        // Analysed as a leftover, nothing at all is kept: both sentences are bought again.
        #expect(analyzed.lastConfirmedSentence == 1)
    }
}
