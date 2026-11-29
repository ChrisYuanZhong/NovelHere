import Foundation
import ListeningContracts
import Testing
@testable import AudioCodec

/// Reading frame headers, and the byte arithmetic built on them.
@Suite struct MP3FramingTests {
    @Test func theHeaderOfAzuresDefaultFormatIsRead() throws {
        // FF F3 64 C4: MPEG-2 Layer III, 48 kbit/s, 24 kHz, mono, no padding, no checksum.
        let header = try #require(MP3FrameHeader([UInt8](Fixture.mp3.prefix(4)), at: 0))
        #expect(header.version == .mpeg2)
        #expect(header.sampleRate == 24_000)
        #expect(header.bitRate == 48_000)
        #expect(header.channelCount == 1)
        #expect(!header.hasPadding && !header.hasChecksum)
        #expect(header.samplesPerFrame == 576)
        #expect(header.frameByteCount == 144)
        #expect(header.canonicalSamplesPerFrame == 576)
        #expect(header.hasConstantFrameLength)
        #expect(header.frameByteCount == MP3StreamFormat.azureDefault.bytesPerFrame)
    }

    @Test func otherLayerThreeStreamsAreRead() throws {
        // MPEG-1, 128 kbit/s, 44.1 kHz, joint stereo: 417 bytes, 418 with padding.
        let plain = try #require(MP3FrameHeader(0xFF, 0xFB, 0x90, 0x64))
        #expect(plain.version == .mpeg1 && plain.sampleRate == 44_100 && plain.bitRate == 128_000)
        #expect(plain.channelCount == 2)
        #expect(plain.samplesPerFrame == 1_152)
        #expect(plain.frameByteCount == 417)
        #expect(plain.sideInfoByteCount == 32)
        #expect(plain.canonicalSamplesPerFrame == nil)
        #expect(!plain.hasConstantFrameLength)
        let padded = try #require(MP3FrameHeader(0xFF, 0xFB, 0x92, 0x64))
        #expect(padded.frameByteCount == 418)
        #expect(padded.isSameStream(as: plain))
        // With a checksum (protection bit 0).
        #expect(MP3FrameHeader(0xFF, 0xFA, 0x90, 0x64)?.hasChecksum == true)
        // MPEG-2.5, 8 kbit/s, 8 kHz, mono.
        let low = try #require(MP3FrameHeader(0xFF, 0xE3, 0x18, 0xC4))
        #expect(low.version == .mpeg25 && low.sampleRate == 8_000 && low.bitRate == 8_000)
        #expect(low.frameByteCount == 72)
        #expect(low.canonicalSamplesPerFrame == 1_728)
        // Azure's 16 kHz and 48 kHz formats.
        #expect(MP3FrameHeader(0xFF, 0xF3, 0x48, 0xC4)?.canonicalSamplesPerFrame == 864)
        #expect(MP3FrameHeader(0xFF, 0xFB, 0x74, 0xC4)?.canonicalSamplesPerFrame == 576)
    }

    @Test func bytesThatAreNotALayerThreeHeaderAreRefused() {
        #expect(MP3FrameHeader(0xFE, 0xF3, 0x64, 0xC4) == nil) // no sync
        #expect(MP3FrameHeader(0xFF, 0x13, 0x64, 0xC4) == nil) // no sync in the second byte
        #expect(MP3FrameHeader(0xFF, 0xEB, 0x64, 0xC4) == nil) // reserved version
        #expect(MP3FrameHeader(0xFF, 0xF5, 0x64, 0xC4) == nil) // Layer II
        #expect(MP3FrameHeader(0xFF, 0xF3, 0x04, 0xC4) == nil) // free format
        #expect(MP3FrameHeader(0xFF, 0xF3, 0xF4, 0xC4) == nil) // bit rate index 15
        #expect(MP3FrameHeader(0xFF, 0xF3, 0x6C, 0xC4) == nil) // reserved sample rate
        #expect(MP3FrameHeader([0xFF, 0xF3, 0x64], at: 0) == nil)
    }

    @Test func theFramerGivesEveryFrameWithItsPlace() throws {
        var framer = MP3Framer()
        var frames: [MP3Framer.Frame] = []
        for start in stride(from: 0, to: Fixture.mp3.count, by: 1_000) {
            framer.append(Fixture.mp3.subdata(in: start..<min(Fixture.mp3.count, start + 1_000)))
            while let frame = try framer.next(atEnd: false) { frames.append(frame) }
        }
        // Once the first frame is confirmed by the second, each frame is given out as
        // soon as it is whole.
        #expect(frames.count == Fixture.frameCount)
        #expect(try framer.next(atEnd: true) == nil)
        #expect(frames.indices.allSatisfy { frames[$0].index == $0 && frames[$0].byteOffset == $0 * 144 })
        #expect(frames.allSatisfy { $0.bytes.count == 144 })
        #expect(framer.streamHeader?.bitRate == 48_000)
        #expect(!framer.hasVariableBitRateTag)
    }

    @Test func aSeekTableFrameMarksAStreamOfUnevenFrames() throws {
        var information = Data(Fixture.mp3.prefix(4)) + Data(count: Fixture.frameLength - 4)
        information.replaceSubrange(13..<17, with: Data("Xing".utf8))
        var framer = MP3Framer()
        framer.append(information + Fixture.mp3.prefix(1_440))
        let first = try #require(try framer.next(atEnd: false))
        #expect(first.index == 0)
        #expect(first.byteOffset == Fixture.frameLength)
        #expect(framer.hasVariableBitRateTag)
    }

    @Test func theFrameMapAgreesWithTheArithmeticForAzuresFormat() throws {
        let decoder = MP3StreamDecoder()
        _ = try decoder.decode(Fixture.mp3)
        _ = try decoder.finish()
        let map = decoder.frames
        let format = MP3StreamFormat.azureDefault
        #expect(map.sampleRate == 24_000 && map.samplesPerFrame == 576)
        #expect(map.frameCount == format.frameCount(inBytes: Fixture.mp3.count))
        #expect(abs(map.duration - format.duration(ofBytes: Fixture.mp3.count)) < 1e-9)
        for seconds in [-1, 0, 0.01, 0.024, 0.0241, 0.047, 0.048, 1, 7.777, 16.175, 16.176, 100, .infinity, .nan] {
            #expect(map.byteCount(keepingSeconds: seconds) == min(format.byteCount(keepingSeconds: seconds), Fixture.mp3.count), "\(seconds)")
        }
    }

    @Test func theFileCanBeCutAtTheFrameBoundaryBeforeOrAfterATime() throws {
        let decoder = MP3StreamDecoder()
        _ = try decoder.decode(Fixture.mp3)
        let map = decoder.frames
        // 1.000 s is 41.67 frames.
        #expect(map.frameCount(keepingSeconds: 1) == 41)
        #expect(map.byteCount(keepingSeconds: 1) == 41 * 144)
        #expect(map.frameCount(coveringSeconds: 1) == 42)
        #expect(map.byteCount(coveringSeconds: 1) == 42 * 144)
        #expect(map.seconds(ofFrames: 42) == 1.008)
        // A time on a boundary is that boundary either way.
        #expect(map.byteCount(keepingSeconds: 0.48) == 20 * 144)
        #expect(map.byteCount(coveringSeconds: 0.48) == 20 * 144)
        // Nothing before the start, nothing past what is there.
        #expect(map.byteCount(coveringSeconds: 0) == 0)
        #expect(map.byteCount(coveringSeconds: 1_000) == map.byteCount)
    }

    @Test func theFrameMapCountsWhatLiesInFrontOfTheFrames() throws {
        let tag = Data([0x49, 0x44, 0x33, 4, 0, 0, 0, 0, 0, 20]) + Data(count: 20)
        let decoder = MP3StreamDecoder()
        _ = try decoder.decode(tag + Fixture.mp3.prefix(1_440))
        _ = try decoder.finish()
        #expect(decoder.frames.frameCount == 10)
        #expect(decoder.frames.byteCount(ofFrames: 1) == 30 + 144)
        #expect(decoder.frames.byteCount(keepingSeconds: 0.05) == 30 + 2 * 144)
        #expect(decoder.frames.byteCount == 30 + 1_440)
    }

    @Test func aStartInTheMiddleBeginsTenFramesEarly() throws {
        let header = try #require(MP3FrameHeader(0xFF, 0xF3, 0x64, 0xC4))
        #expect(MP3SeekPlan(startSample: 0, header: header) == MP3SeekPlan(startSample: 5_759, header: header))
        #expect(MP3SeekPlan(startSample: 0, header: header).firstDecodedFrame == 0)
        // Sample 100,000 is in frame 173; 1,024 bytes are 8 frames, and two more.
        let plan = MP3SeekPlan(startSample: 100_000, header: header)
        #expect(plan.firstDecodedFrame == 163)
        #expect(plan.firstDecodedSample == 163 * 576)
    }

    @Test func aStartInAResampledStreamBeginsOnAWholeCanonicalSample() throws {
        // 22.05 kHz: 576 samples are 626.94 canonical ones; every 49th frame starts on one.
        let header = try #require(MP3FrameHeader(0xFF, 0xF3, 0x40, 0xC4))
        #expect(header.sampleRate == 22_050)
        let plan = MP3SeekPlan(startSample: 240_000, header: header)
        #expect(plan.firstDecodedFrame % 49 == 0)
        #expect(plan.firstDecodedFrame > 0 && plan.firstDecodedSample <= 240_000)
        #expect(plan.firstDecodedSample * 22_050 == plan.firstDecodedFrame * 576 * 24_000)
        // 16 kHz: every frame does.
        let sixteen = try #require(MP3FrameHeader(0xFF, 0xF3, 0x48, 0xC4))
        #expect(MP3SeekPlan(startSample: 86_400, header: sixteen).firstDecodedSample == (100 - 10) * 864)
    }
}
