import Foundation
import ListeningContracts
import Testing
@testable import AudioCodec

/// M0 spike h on the fixture that is part of the repository, and what the decoder does
/// with bytes that are not a clean stream.
@Suite struct MP3StreamDecoderTests {
    @Test(arguments: [720, 6_480, 32_768])
    func streamedBlocksEqualTheWholeFileDecode(blockSize: Int) throws {
        let streamed = try streamDecode(Fixture.mp3, blockSize: blockSize)
        #expect(streamed.count == Fixture.frameCount * Fixture.samplesPerFrame)
        // Offset 0: the same sample at the same index.
        #expect(streamed == Fixture.reference)
    }

    @Test func everyBlockOfWholeFramesGivesAudio() throws {
        // "No silent buffers": a block is never answered with nothing or with zeros
        // where the whole-file decode has sound.
        let blocks = try streamDecodeBlocks(Fixture.mp3, blockSize: 720)
        var index = 0
        for block in blocks.dropLast() {
            #expect(!block.isEmpty)
            let reference = Fixture.reference[index..<(index + block.count)]
            #expect(block.allSatisfy { $0 == 0 } == reference.allSatisfy { $0 == 0 })
            index += block.count
        }
    }

    @Test(arguments: [1, 7, 143, 144, 145, 1_000, 4_096, 97_056])
    func theSamplesDoNotDependOnHowTheBytesWereCut(blockSize: Int) throws {
        #expect(try streamDecode(Fixture.mp3, blockSize: blockSize) == Fixture.reference)
    }

    @Test func aStreamCutInsideAFrameGivesItsWholeFrames() throws {
        let frames = 347
        let cut = Fixture.mp3.prefix(frames * Fixture.frameLength + 32)
        let samples = try streamDecode(Data(cut), blockSize: 720)
        #expect(samples.count == frames * Fixture.samplesPerFrame)
        // The last frame overlaps into the one that is missing; everything before is exact.
        let exact = (frames - 2) * Fixture.samplesPerFrame
        #expect(Array(samples[..<exact]) == Array(Fixture.reference[..<exact]))
    }

    @Test func noBytesAreNoAudioAndNoError() throws {
        let decoder = MP3StreamDecoder()
        #expect(try decoder.decode(Data()).isEmpty)
        #expect(try decoder.finish().isEmpty)
        #expect(decoder.frames.frameCount == 0)
    }

    @Test func bytesWithoutAFrameAreRefused() {
        // A short answer that is not audio: known at the end.
        #expect(throws: MP3DecodeError.notMP3) { try streamDecode(noise(count: 1_000), blockSize: 100) }
        #expect(throws: MP3DecodeError.notMP3) { try streamDecode(Data("<html><body>Sign in</body></html>".utf8), blockSize: 8) }
        // A long one: given up on while it arrives, without buffering it.
        let decoder = MP3StreamDecoder()
        #expect(throws: MP3DecodeError.notMP3) {
            for _ in 0..<100 { _ = try decoder.decode(noise(count: 1_024)) }
        }
    }

    @Test func aLoneHeaderInNoiseIsNotTakenForAStream() {
        var bytes = noise(count: 2_000)
        bytes.replaceSubrange(500..<504, with: Fixture.mp3.prefix(4))
        #expect(throws: MP3DecodeError.notMP3) { try streamDecode(bytes, blockSize: 256) }
    }

    @Test func aTagAndAnInformationFrameInFrontAreSkipped() throws {
        // ID3v2.3 with 40,000 bytes of body (the size as four 7-bit digits: 0, 2, 56, 64):
        // more than would be searched for a frame, as a cover picture is.
        var tagged = Data([0x49, 0x44, 0x33, 3, 0, 0, 0, 2, 56, 64]) + noise(count: 40_000)
        // A frame that says "Info" where a decoder would look for audio.
        var information = Data(Fixture.mp3.prefix(4)) + Data(count: Fixture.frameLength - 4)
        information.replaceSubrange(13..<17, with: Data("Info".utf8))
        tagged += information + Fixture.mp3
        for blockSize in [7, 311, 4_096] {
            #expect(try streamDecode(tagged, blockSize: blockSize) == Fixture.reference)
        }
    }

    @Test func strayBytesBetweenFramesAreSteppedOver() throws {
        let cut = 300 * Fixture.frameLength
        let broken = Fixture.mp3.prefix(cut) + noise(count: 100) + Fixture.mp3.suffix(from: cut)
        let decoder = MP3StreamDecoder()
        var samples = try decoder.decode(Data(broken))
        samples += try decoder.finish()
        #expect(samples.count == Fixture.frameCount * Fixture.samplesPerFrame)
        #expect(decoder.frames.frameCount == Fixture.frameCount)
        #expect(decoder.frames.byteCount == broken.count)
        #expect(decoder.frames.byteCount(ofFrames: 300) == cut)
        #expect(decoder.frames.byteCount(ofFrames: 301) == cut + 100 + Fixture.frameLength)
    }

    @Test func aFrameThatCannotBeDecodedBecomesSilenceOfItsLength() throws {
        var broken = Fixture.mp3
        let damaged = 200
        // The header stays; what follows it is noise.
        broken.replaceSubrange((damaged * 144 + 4)..<((damaged + 1) * 144), with: Data(repeating: 0xFF, count: 140))
        let samples = try streamDecode(broken, blockSize: 720)
        #expect(samples.count == Fixture.reference.count)
        #expect(samples.allSatisfy { $0.isFinite && abs($0) <= 1.5 })
        let before = (damaged - 2) * Fixture.samplesPerFrame
        #expect(Array(samples[..<before]) == Array(Fixture.reference[..<before]))
        // Positions after the damage are where they were.
        let after = (damaged + 12) * Fixture.samplesPerFrame
        #expect(Array(samples[after...]) == Array(Fixture.reference[after...]))
    }

    @Test func aFirstFrameThatCannotBeDecodedIsSilenceAndMovesNothingBehindIt() throws {
        // A stream that begins in the middle of speech.
        let stream = Data(Fixture.mp3.suffix(from: 100 * Fixture.frameLength))
        let reference = try streamDecode(stream, blockSize: 720)
        var broken = stream
        broken.replaceSubrange(4..<Fixture.frameLength, with: Data(repeating: 0xFF, count: Fixture.frameLength - 4))
        let samples = try streamDecode(broken, blockSize: 720)
        #expect(samples.count == reference.count)
        #expect(samples.prefix(Fixture.samplesPerFrame).allSatisfy { $0 == 0 })
        // The decoder starts with the second frame, and its samples are that frame's.
        let after = 12 * Fixture.samplesPerFrame
        #expect(Array(samples[after...]) == Array(reference[after...]))
    }

    /// `frames` of the fixture's first `count`, their headers kept and the rest overwritten.
    private func fixture(frames count: Int, undecodable frames: Range<Int>) -> Data {
        var bytes = Data(Fixture.mp3.prefix(count * Fixture.frameLength))
        for frame in frames {
            let start = frame * Fixture.frameLength
            bytes.replaceSubrange((start + 4)..<(start + Fixture.frameLength), with: Data(repeating: 0xFF, count: Fixture.frameLength - 4))
        }
        return bytes
    }

    @Test func threeUndecodableFramesInARowAreSilenceOfTheirLength() throws {
        let samples = try streamDecode(fixture(frames: 60, undecodable: 20..<23), blockSize: 720)
        #expect(samples.count == 60 * Fixture.samplesPerFrame)
        // Behind the damage every sample is where it was (the last two frames of a stream
        // that stops here lean on a frame that is missing).
        let unharmed = ((23 + 12) * Fixture.samplesPerFrame)..<(58 * Fixture.samplesPerFrame)
        #expect(Array(samples[unharmed]) == Array(Fixture.reference[unharmed]))
        // Nothing but such frames: the silence is given out at the end.
        let silence = try streamDecode(fixture(frames: 2, undecodable: 0..<2), blockSize: 100)
        #expect(silence == [Float](repeating: 0, count: 2 * Fixture.samplesPerFrame))
    }

    @Test func aFourthUndecodableFrameInARowFailsTheDecode() async throws {
        // Measured: the system decoder drops three such frames and gives up at the fourth.
        let broken = fixture(frames: 60, undecodable: 20..<24)
        let decoder = MP3StreamDecoder()
        var failure: MP3DecodeError?
        do {
            _ = try decoder.decode(broken)
        } catch {
            failure = error
        }
        guard case .decoderFailed = failure else {
            Issue.record("expected the decoder to fail, got \(String(describing: failure))")
            return
        }
        // The analysis names the error and describes the audio in front of the damage.
        let audio = try await PieceAnalyzer.analyze(bytes: GrowingBytes(broken, ended: true), sentences: [])
        #expect(audio.decodeError == failure)
        #expect(audio.sampleCount == 0)
        // A source fails its pull.
        let source = MP3PCMSource(bytes: GrowingBytes(broken, ended: true))
        await #expect(throws: MP3DecodeError.self) { while try await source.next(maxSamples: 4_800) != nil {} }
    }

    @Test func damagedStreamsDecodeWithoutACrashAndKeepTheirTimeline() throws {
        // A fixed pseudo-random sequence of damage to 2.9 s of the fixture: bytes
        // overwritten, the stream cut short, stray bytes put in, bytes taken out.
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        func random(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(bound))
        }
        let source = Data(Fixture.mp3.prefix(120 * Fixture.frameLength))
        for round in 0..<120 {
            var bytes = source
            switch round % 4 {
            case 0:
                for _ in 0..<(1 + random(40)) { bytes[random(bytes.count)] = UInt8(random(256)) }
            case 1:
                bytes = Data(bytes.prefix(random(bytes.count)))
            case 2:
                bytes.insert(contentsOf: (0..<(1 + random(300))).map { _ in UInt8(random(256)) }, at: random(bytes.count))
            default:
                let start = random(bytes.count - 400)
                bytes.removeSubrange(start..<(start + 1 + random(399)))
            }
            let decoder = MP3StreamDecoder()
            var samples: [Float] = []
            let blockSize = 1 + random(2_000)
            do {
                for start in stride(from: 0, to: bytes.count, by: blockSize) {
                    samples += try decoder.decode(bytes.subdata(in: start..<min(bytes.count, start + blockSize)))
                }
                samples += try decoder.finish()
            } catch {
                // Only a stream cut down to less than two frames may be refused.
                let isTooShortToBeAStream = error == .notMP3 && bytes.count < 2 * Fixture.frameLength + 4
                #expect(isTooShortToBeAStream, "round \(round)")
                continue
            }
            #expect(samples.allSatisfy { $0.isFinite }, "round \(round)")
            // Every frame that was found stands for its 576 samples, decodable or not:
            // positions behind the damage are where the frame count puts them.
            #expect(samples.count == decoder.frames.frameCount * Fixture.samplesPerFrame, "round \(round)")
        }
    }

    @Test func aStreamAtAnotherRateIsResampledOntoTheCanonicalTimeline() throws {
        let stream = SixteenKilohertz.mp3
        let native = wholeFileDecode(stream)
        #expect(native.count == Fixture.reference.count)
        let samples = try streamDecode(stream, blockSize: 720)
        // 576 samples at 16 kHz are 864 at 24 kHz.
        #expect(samples.count == Fixture.frameCount * 864)
        #expect(try streamDecode(stream, blockSize: 1) == samples)
        // The same audio at the same times as the system's own conversion of the whole
        // 16 kHz decode in one go.
        let reference = wholeResample(native, from: 16_000)
        #expect(samples.count == reference.count)
        #expect(zip(samples, reference).allSatisfy { abs($0 - $1) < 1e-4 })
    }
}

/// The fixture relabelled as a 16 kHz, 32 kbit/s stream: the frames keep their length of
/// 144 bytes, so only the two header bits pairs change. It decodes to slow, low speech,
/// which is all that is needed to test a rate that is not canonical.
enum SixteenKilohertz {
    static let mp3: Data = {
        var bytes = Fixture.mp3
        for frame in 0..<Fixture.frameCount {
            let index = frame * Fixture.frameLength + 2
            bytes[index] = 0x48 | (bytes[index] & 0x03)
        }
        return bytes
    }()
}

/// Spike h on the six spoken responses and the three edge responses of spike a.
@Suite(.enabled(if: SpikeAudio.isAvailable, "the spike audio is not on this machine"))
struct SpikeAudioDecodeGate {
    /// One response after the other, so that the printed times mean something.
    @Test(.serialized, arguments: SpikeAudio.names)
    func streamedBlocksEqualTheWholeFileDecode(name: String) throws {
        let mp3 = try SpikeAudio.mp3(name)
        let clock = ContinuousClock()
        var reference: [Float] = []
        let wholeFileTime = clock.measure { reference = wholeFileDecode(mp3) }
        var report = "spike h \(name): \(mp3.count) bytes, \(reference.count) samples, whole-file \(wholeFileTime)"
        for blockSize in [720, 6_480, 32_768] {
            var blocks: [[Float]] = []
            let time = try clock.measure { blocks = try streamDecodeBlocks(mp3, blockSize: blockSize) }
            let streamed = blocks.flatMap { $0 }
            #expect(streamed.count == reference.count)
            #expect(streamed == reference)
            #expect(blocks.dropLast().allSatisfy { !$0.isEmpty })
            let mismatches = streamed == reference ? 0 : zip(streamed, reference).filter { $0 != $1 }.count
            report += "\n  blocks of \(blockSize): offset 0, \(mismatches) samples differ, \(time)"
        }
        print(report)
    }

    /// How many frames a decoder that starts in the middle gets wrong: what the pre-roll
    /// of `MP3SeekPlan` must cover.
    @Test(arguments: SpikeAudio.names)
    func aDecoderStartedAtAFrameBoundaryIsExactAfterAFewFrames(name: String) throws {
        let mp3 = try SpikeAudio.mp3(name)
        let reference = wholeFileDecode(mp3)
        let header = try #require(MP3FrameHeader([UInt8](mp3.prefix(4)), at: 0))
        let length = header.frameByteCount, samplesPerFrame = header.samplesPerFrame
        let fed = 16
        var worst = 0, starts = 0
        for start in stride(from: 1, to: mp3.count / length - fed, by: 3) {
            let decoder = MP3StreamDecoder(
                byteOffset: start * length, frameIndex: start, streamHeader: header, firstDecodedFrame: start)
            let samples = try decoder.decode(mp3.subdata(in: (start * length)..<((start + fed) * length)))
            // The decoder keeps less than a frame back, so all but the last two are out.
            for frame in (0..<(fed - 2)).reversed() {
                let range = (frame * samplesPerFrame)..<((frame + 1) * samplesPerFrame)
                let expected = reference[(start * samplesPerFrame + range.lowerBound)..<(start * samplesPerFrame + range.upperBound)]
                if samples[range] != expected {
                    worst = max(worst, frame + 1)
                    break
                }
            }
            starts += 1
        }
        print("spike h \(name): a decoder started at a frame boundary is wrong for at most \(worst) frames (\(starts) starts)")
        #expect(worst <= 4)
    }
}
