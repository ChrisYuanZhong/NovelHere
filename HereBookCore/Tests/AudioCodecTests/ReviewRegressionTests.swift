import Foundation
import ListeningContracts
import Testing
import TTSPlanning
@testable import AudioCodec

/// Defects found in review, kept as regression tests. Each test states the behavior the
/// module promises and failed while the defect was there.

/// A response still arriving must not take a comma's pause for a sentence end: its audio
/// is entered only at the ends the alignment confirms (PLAN 6.4 rule 3). The voice's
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
        // Nothing has ended: the second sentence is no entry point.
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
    /// the first sentence ends at its real end, not at its comma.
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
        let whole = try await PieceAnalyzer(bytes: GrowingBytes(mp3, ended: true), sentences: sentences).analyze()
        let placements = whole.alignment(isComplete: true).placements.map { $0! }
        let comma = try #require(whole.silences.first { abs($0.start - 115.96) < 0.006 && abs($0.duration - 0.30) < 0.006 })
        let startFrame = (placements[first - 1].silence.endSample - 3_120) / 576
        let endFrame = (comma.endSample + 12_000) / 576
        let bytes = mp3.subdata(in: (startFrame * 144)..<(endFrame * 144))
        let ends = placements[first...].map { Double($0.silence.startSample - startFrame * 576) / 24_000 }
        return (bytes, Array(sentences[first...]), ends)
    }

    @Test func aPieceCutInItsFirstSentenceAfterACommaConfirmsNoEnd() async throws {
        let piece = try await Self.piece(from: 18)
        let audio = try await PieceAnalyzer(bytes: GrowingBytes(piece.bytes, ended: true), sentences: piece.sentences).analyze()
        #expect(piece.ends[0] > audio.duration + 1.5)
        // Sentence 18 had not ended: its comma is no entry point.
        #expect(audio.lastConfirmedSentence == nil)
    }

    @Test func aPieceCutInItsSecondSentenceAfterACommaConfirmsTheFirstEnd() async throws {
        let piece = try await Self.piece(from: 17)
        let audio = try await PieceAnalyzer(bytes: GrowingBytes(piece.bytes, ended: true), sentences: piece.sentences).analyze()
        // Sentence 17 ended with its 0.69 s pause; sentence 18 had not ended.
        #expect(audio.lastConfirmedSentence == 0)
        // At its real end, not at a comma inside it.
        let end = audio.alignment(isComplete: false).placements[0]?.silence.start
        #expect(end.map { abs($0 - piece.ends[0]) < 0.05 } == true,
                "end placed at \(end.map { String(format: "%.2f", $0) } ?? "-") s; sentence 0 really ends at \(String(format: "%.2f", piece.ends[0])) s")
    }
}

/// A 200 that stops being decodable part-way through (four undecodable frames in a row):
/// at a clean end it is the provider's error (decision 81: `.undecodable`), after a broken
/// transfer nothing of it is kept, and `wholeTiming()` must not place a sentence in audio
/// that was never decoded either.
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
        let truth = try await PieceAnalyzer(bytes: GrowingBytes(Self.triple, ended: true), sentences: Self.sentences).analyze()
            .wholeTiming().sentenceOffsets!
        // Damage 24 s in, inside the third sentence.
        let audio = try await PieceAnalyzer(
            bytes: GrowingBytes(Self.damaged(Self.triple, frames: 1_000..<1_004), ended: true), sentences: Self.sentences).analyze()
        #expect(audio.decodeError != nil)
        #expect(audio.check == .undecodable)
        let offsets = try #require(audio.wholeTiming().sentenceOffsets)
        for (index, offset) in offsets.enumerated().dropFirst() where offset.isEntryPoint {
            #expect(abs(offset.time - truth[index].time) < 0.05,
                    "sentence \(index) entered at \(String(format: "%.2f", offset.time)) s with confidence \(String(format: "%.2f", offset.confidence)); it starts at \(String(format: "%.2f", truth[index].time)) s")
        }
    }

    @Test func theAnalysisReturnsOnlyOnceTheBytesHaveEnded() async throws {
        // PieceAnalyzer's documentation: "returns once the bytes have ended".
        let bytes = GrowingBytes(Self.damaged(Fixture.mp3, frames: 100..<104))
        let analysis = Task { try await PieceAnalyzer(bytes: bytes, sentences: alignmentSentences(for: Fixture.text)).analyze() }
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
