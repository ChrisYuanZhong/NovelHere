import Foundation
import ListeningContracts
import Testing
@testable import AudioCodec

/// Decision 81: whether an answer arrived whole is the connection's fact, and what its bytes
/// are is a fact of their format (`AnalyzedAudio.check`). Nothing about how the audio sounds
/// (its closing silence, a breath, its length, its loudness) decides either. The silences
/// and the aligner only time the sentences.
@Suite struct WholeAnswerTests {
    static let sentences = alignmentSentences(for: Fixture.text)

    private func analyze(_ mp3: Data) async throws -> AnalyzedAudio {
        try await PieceAnalyzer(bytes: GrowingBytes(mp3, ended: true), sentences: Self.sentences).analyze()
    }

    /// Whole frames are valid audio wherever the body ends, in speech, in a pause or in
    /// the padding; a byte more or less than a frame boundary is stray data. No threshold
    /// sits between the two.
    @Test func everyFrameBoundaryIsValidAndEveryByteBetweenIsStray() async throws {
        for frames in stride(from: 1, through: Fixture.frameCount, by: 37) {
            let whole = try await analyze(Data(Fixture.mp3.prefix(frames * Fixture.frameLength)))
            #expect(whole.check == .valid, "\(frames) frames")
            let ragged = try await analyze(Data(Fixture.mp3.prefix(frames * Fixture.frameLength + 1 + frames % 140)))
            #expect(ragged.check == .strayBytes, "\(frames) frames and a part")
        }
        #expect(try await analyze(Fixture.mp3).check == .valid)
    }

    /// The drives of 2026-12-02 ended in a breath, then 0.27 to 0.28 s of digital zeros at
    /// 1.25x: decision 80 needed 0.32 s and took both whole answers for cut. Built here as
    /// PCM (a tone for the speech, noise at about -45 dBFS for the breath): the closing
    /// silence is what it was, it decides nothing, and the last sentence ends after the
    /// breath, so a join that stops at `speechEnd` keeps it.
    @Test func aBreathBeforeTheClosingSilenceIsAudioLikeAnyOther() {
        var audio = SyntheticSpeech()
        audio.silence(0.13)
        audio.sentence(30)
        audio.speech(6.0)
        let breathStart = audio.time + 0.06
        audio.silence(0.06)
        audio.speech(0.16, amplitude: 0.0056)  // -45 dBFS: above the -50 dBFS of a silence
        audio.silence(0.272)
        var sentences = audio.sentences
        sentences.append(AlignmentSentence(characterCount: 47, endsWithSentenceFinalPunctuation: true))
        var pass = PCMAnalysisPass()
        pass.add(audio.samples)
        let analyzed = AnalyzedAudio(pass: pass, sentences: sentences, secondsPerCharacter: 0.18, speed: 1.25)

        #expect(abs(analyzed.trailingSilence - 0.272) < 0.011)
        #expect(analyzed.trailingSilence < 0.4 / 1.25)
        let timing = analyzed.wholeTiming()
        #expect(timing.sentenceOffsets?.count == 2)
        #expect((timing.speechEnd ?? 0) > breathStart + 0.15)
        #expect(abs(timing.duration - audio.time) < 1e-9)
    }

    /// The responses of spike a, where they are on this machine: every one is valid audio,
    /// the answer to "……！？" (0.456 s, nothing above -50 dBFS) included.
    @Test(.enabled(if: SpikeAudio.isAvailable, "the spike audio is not on this machine"), arguments: SpikeAudio.names)
    func everySpikeAnswerIsValidAudio(name: String) async throws {
        let audio = try await PieceAnalyzer(bytes: GrowingBytes(try SpikeAudio.mp3(name), ended: true), sentences: []).analyze()
        #expect(audio.check == .valid)
    }
}

/// The format's own tags are part of it where encoders write them (`MP3Metadata`): an ID3v2
/// tag (and an information frame) in front of the first audio frame, APE and ID3v1 tags
/// behind the last. A provider that tags its MP3 so sends valid audio. Anything else
/// between frames, a tag included, is stray: the frames of valid audio are contiguous.
@Suite struct FormatTagTests {
    /// "TAG" and 125 bytes of fields.
    static let id3v1 = Data("TAG".utf8) + Data("A title".utf8) + Data(count: 118)

    /// An ID3v2.3 tag with `body` bytes after its ten-byte header.
    static func id3v2(body: Int) -> Data {
        let size = [21, 14, 7, 0].map { UInt8((body >> $0) & 0x7F) }
        return Data("ID3".utf8) + Data([3, 0, 0]) + Data(size) + Data(repeating: 0x20, count: body)
    }

    /// An APEv2 tag of one item, with or without its header; `declaredSize` overrides the
    /// size both the header and the footer give.
    static func ape(withHeader: Bool, declaredSize: Int? = nil) -> Data {
        let item = littleEndian(5) + littleEndian(0) + Data("Title".utf8) + Data([0]) + Data("Hello".utf8)
        let size = declaredSize ?? item.count + 32
        func block(isHeader: Bool) -> Data {
            let flags = (withHeader ? 1 << 31 : 0) | (isHeader ? 1 << 29 : 0)
            return Data("APETAGEX".utf8) + littleEndian(2_000) + littleEndian(size) + littleEndian(1)
                + littleEndian(flags) + Data(count: 8)
        }
        return (withHeader ? block(isHeader: true) : Data()) + item + block(isHeader: false)
    }

    private static func littleEndian(_ value: Int) -> Data {
        Data((0..<4).map { UInt8((value >> (8 * $0)) & 0xFF) })
    }

    /// What the decoder makes of `bytes` fed in blocks of `blockSize`: frames, stray bytes,
    /// samples.
    private func decode(_ bytes: Data, blockSize: Int) throws -> (frames: Int, stray: Int, samples: Int) {
        let decoder = MP3StreamDecoder()
        var samples = 0
        var offset = 0
        while offset < bytes.count {
            let end = min(offset + blockSize, bytes.count)
            samples += try decoder.decode(bytes.subdata(in: offset..<end)).count
            offset = end
        }
        samples += try decoder.finish().count
        return (decoder.frames.frameCount, decoder.strayByteCount, samples)
    }

    private func expectValid(
        _ bytes: Data, frames: Int = Fixture.frameCount, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        for blockSize in [5, 144, 1_000, 100_000] {
            let decoded = try decode(bytes, blockSize: blockSize)
            #expect(decoded.frames == frames, "blocks of \(blockSize)", sourceLocation: sourceLocation)
            #expect(decoded.stray == 0, "blocks of \(blockSize)", sourceLocation: sourceLocation)
            #expect(decoded.samples == frames * Fixture.samplesPerFrame, "blocks of \(blockSize)", sourceLocation: sourceLocation)
        }
        let analysis = try await PieceAnalyzer(bytes: GrowingBytes(bytes, ended: true), sentences: []).analyze()
        #expect(analysis.check == .valid, sourceLocation: sourceLocation)
    }

    private func expectStray(_ bytes: Data, _ count: Int, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for blockSize in [5, 1_000, 100_000] {
            #expect(try decode(bytes, blockSize: blockSize).stray == count, "blocks of \(blockSize)", sourceLocation: sourceLocation)
        }
        let analysis = try await PieceAnalyzer(bytes: GrowingBytes(bytes, ended: true), sentences: []).analyze()
        #expect(analysis.check == .strayBytes, sourceLocation: sourceLocation)
    }

    /// Bytes that are not valid audio: stray bytes in every block size.
    private func expectInvalid(_ bytes: Data, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        for blockSize in [5, 1_000, 100_000] {
            #expect(try decode(bytes, blockSize: blockSize).stray > 0, "blocks of \(blockSize)", sourceLocation: sourceLocation)
        }
        let analysis = try await PieceAnalyzer(bytes: GrowingBytes(bytes, ended: true), sentences: []).analyze()
        #expect(analysis.check == .strayBytes, sourceLocation: sourceLocation)
    }

    @Test func anID3v1TrailerIsPartOfTheFormat() async throws {
        try await expectValid(Fixture.mp3 + Self.id3v1)
    }

    @Test func anAPETagIsPartOfTheFormatWithOrWithoutItsHeader() async throws {
        try await expectValid(Fixture.mp3 + Self.ape(withHeader: true))
        try await expectValid(Fixture.mp3 + Self.ape(withHeader: false))
        // Behind it, an ID3v1 trailer, as taggers write both.
        try await expectValid(Fixture.mp3 + Self.ape(withHeader: false) + Self.id3v1)
        try await expectValid(Fixture.mp3 + Self.ape(withHeader: true) + Self.id3v1)
        // A footer alone: a tag with no items.
        try await expectValid(Fixture.mp3 + Data(Self.ape(withHeader: false).suffix(32)).replacing(32, at: 12))
    }

    /// A file as an encoder writes it: an ID3v2 tag, the information frame, the audio, the
    /// trailing tags.
    @Test func aWholeTaggedFileIsValid() async throws {
        var information = Data(Fixture.mp3.prefix(4)) + Data(count: Fixture.frameLength - 4)
        information.replaceSubrange(13..<17, with: Data("Info".utf8))
        try await expectValid(Self.id3v2(body: 5_000) + information + Fixture.mp3 + Self.ape(withHeader: true) + Self.id3v1)
    }

    /// One frame stands on its own when a trailing tag follows it, as at the end of a body.
    @Test func oneFrameAndATrailingTagIsValid() async throws {
        let frame = Fixture.mp3.prefix(Fixture.frameLength)
        try await expectValid(frame + Self.id3v1, frames: 1)
        try await expectValid(frame + Self.ape(withHeader: true), frames: 1)
        try await expectValid(Self.id3v2(body: 50) + frame + Self.id3v1, frames: 1)
    }

    /// An ID3v2 tag behind an audio frame (a body put together from several tagged files)
    /// is not where encoders write it: stray bytes, so the frames are contiguous wherever
    /// the audio is entered (`MP3PCMSource` seeks by frame lengths). The same for a frame
    /// behind a trailing tag.
    @Test func aTagBetweenFramesIsStray() async throws {
        let frame = Fixture.mp3.prefix(Fixture.frameLength)
        let fiveFrames = Fixture.mp3.prefix(5 * Fixture.frameLength)
        try await expectInvalid(frame + Self.id3v2(body: 300) + fiveFrames)
        try await expectStray(Fixture.mp3 + Self.id3v2(body: 300) + Fixture.mp3, Self.id3v2(body: 300).count)
        try await expectInvalid(Fixture.mp3 + Self.id3v1 + Fixture.mp3)
        try await expectInvalid(Fixture.mp3 + Self.ape(withHeader: true) + fiveFrames)
    }

    /// What is no tag stays stray: bytes that only start like one, a tag cut off by the end
    /// of the body, an APE footer whose size does not match the bytes in front of it, and a
    /// tag in the middle of other stray data is no reason to forgive that data.
    @Test func bytesThatAreNoTagStayStray() async throws {
        try await expectStray(Fixture.mp3 + Data("TAG".utf8) + Data(count: 60), 63)
        try await expectStray(Fixture.mp3 + Data("TAX".utf8) + Data(count: 125), 128)
        try await expectStray(Fixture.mp3 + Self.id3v2(body: 1_000).prefix(400), 400)
        try await expectStray(Fixture.mp3 + Self.ape(withHeader: true, declaredSize: 5_000), Self.ape(withHeader: true).count)
        let items = Self.ape(withHeader: false).dropLast(32)
        try await expectStray(Fixture.mp3 + Data([0x55]) + Self.ape(withHeader: false), items.count + 1 + 32)
        try await expectStray(Fixture.mp3 + Data(repeating: 0x55, count: 37) + Self.id3v1, 37 + 128)
    }
}

private extension Data {
    /// A copy with the four bytes at `offset` set to `value`, little-endian.
    func replacing(_ value: Int, at offset: Int) -> Data {
        var copy = Data(self)
        copy.replaceSubrange(offset..<(offset + 4), with: (0..<4).map { UInt8((value >> (8 * $0)) & 0xFF) })
        return copy
    }
}
