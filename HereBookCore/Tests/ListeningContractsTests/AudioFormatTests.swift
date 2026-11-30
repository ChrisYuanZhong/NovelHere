import Foundation
import ListeningContracts
import Testing
import TTSConfig

@Suite struct CanonicalAudioTests {
    @Test func samplesAndSecondsConvertExactly() {
        #expect(CanonicalAudio.sampleRate == 24_000)
        #expect(CanonicalAudio.channelCount == 1)
        #expect(CanonicalAudio.sampleCount(forSeconds: 1) == 24_000)
        #expect(CanonicalAudio.sampleCount(forSeconds: 0.024) == 576)
        #expect(CanonicalAudio.sampleCount(forSeconds: 0.120) == 2_880)
        #expect(CanonicalAudio.seconds(forSamples: 576) == 0.024)
        for samples in [0, 1, 575, 576, 23_999, 24_000, 5_184_000] {
            #expect(CanonicalAudio.sampleCount(forSeconds: CanonicalAudio.seconds(forSamples: samples)) == samples)
        }
    }

    @Test func nonsenseDurationsAreEmpty() {
        #expect(CanonicalAudio.sampleCount(forSeconds: -1) == 0)
        #expect(CanonicalAudio.sampleCount(forSeconds: .nan) == 0)
        #expect(CanonicalAudio.sampleCount(forSeconds: .infinity) == 0)
        #expect(CanonicalAudio.seconds(forSamples: -5) == 0)
    }

    @Test func chunkKnowsWhereItLies() {
        let chunk = PCMChunk(startSample: 1_000, samples: [Float](repeating: 0.5, count: 2_400))
        #expect(chunk.endSample == 3_400)
        #expect(chunk.duration == 0.1)
        #expect(!chunk.isEmpty)
        #expect(PCMChunk(samples: []).isEmpty)
    }

    @Test func clippingKeepsOnlyTheOverlap() {
        let chunk = PCMChunk(startSample: 10, samples: [0, 1, 2, 3, 4, 5])
        #expect(chunk.clipped(to: 0..<100) == chunk)
        #expect(chunk.clipped(to: 12..<14) == PCMChunk(startSample: 12, samples: [2, 3]))
        #expect(chunk.clipped(to: 0..<12) == PCMChunk(startSample: 10, samples: [0, 1]))
        #expect(chunk.clipped(to: 15..<40) == PCMChunk(startSample: 15, samples: [5]))
        #expect(chunk.clipped(to: 0..<10) == nil)
        #expect(chunk.clipped(to: 16..<20) == nil)
        #expect(chunk.clipped(to: 12..<12) == nil)
    }

    /// 0.5x to 2x: the speed is synthesized, and Azure's SSML prosody rate goes to 2x.
    @Test func rateIsHeldToThePlansRange() {
        #expect(PlaybackRate.range == 0.5...2.0)
        #expect(PlaybackRate.clamped(1.25) == 1.25)
        #expect(PlaybackRate.clamped(0.1) == 0.5)
        #expect(PlaybackRate.clamped(9) == 2)
        #expect(PlaybackRate.clamped(.nan) == 1)
        #expect(PlaybackRate.clamped(.infinity) == 1)
    }
}

@Suite struct MP3StreamFormatTests {
    /// The figures measured in docs/spikes/azure-measurements.md.
    @Test func defaultFormatIsWhatAzureWasMeasuredToSend() throws {
        let format = MP3StreamFormat.azureDefault
        #expect(format.bytesPerFrame == 144)
        #expect(format.samplesPerFrame == 576)
        #expect(format.frameDuration == 0.024)
        #expect(format.bytesPerSecond == 6_000)
        #expect(try #require(MP3StreamFormat(azureOutputFormat: AzureVoiceConfig.defaultOutputFormat)) == format)
        // One frame of this stream is exactly one frame's worth of canonical samples.
        #expect(format.canonicalSampleCount(inBytes: 144) == 576)
        #expect(format.canonicalSampleCount(inBytes: 6_000 * 60) == CanonicalAudio.sampleRate * 60)
    }

    @Test(arguments: [
        ("audio-16khz-32kbitrate-mono-mp3", 16_000, 32_000, 144, 576),
        ("audio-16khz-64kbitrate-mono-mp3", 16_000, 64_000, 288, 576),
        ("audio-16khz-128kbitrate-mono-mp3", 16_000, 128_000, 576, 576),
        ("audio-24khz-48kbitrate-mono-mp3", 24_000, 48_000, 144, 576),
        ("audio-24khz-96kbitrate-mono-mp3", 24_000, 96_000, 288, 576),
        ("audio-24khz-160kbitrate-mono-mp3", 24_000, 160_000, 480, 576),
        ("audio-48khz-96kbitrate-mono-mp3", 48_000, 96_000, 288, 1_152),
        ("audio-48khz-192kbitrate-mono-mp3", 48_000, 192_000, 576, 1_152),
        ("AUDIO-24KHZ-48KBITRATE-MONO-MP3", 24_000, 48_000, 144, 576),
    ])
    func azureMP3NamesParse(name: String, sampleRate: Int, bitRate: Int, frameBytes: Int, frameSamples: Int) throws {
        let format = try #require(MP3StreamFormat(azureOutputFormat: name))
        #expect(format.sampleRate == sampleRate)
        #expect(format.bitRate == bitRate)
        #expect(format.bytesPerFrame == frameBytes)
        #expect(format.samplesPerFrame == frameSamples)
        // Constant bit rate: a frame's bytes are its share of a second's bytes.
        #expect(format.bytesPerFrame * sampleRate == format.bytesPerSecond * frameSamples)
        #expect(abs(format.duration(ofBytes: format.bytesPerSecond * 9) - 9) < format.frameDuration)
    }

    @Test(arguments: [
        "riff-24khz-16bit-mono-pcm", "raw-24khz-16bit-mono-pcm", "audio-24khz-48kbitrate-mono-opus",
        "ogg-24khz-16bit-mono-opus", "webm-24khz-16bit-mono-opus", "audio-24khz-48kbitrate-stereo-mp3",
        "audio-khz-48kbitrate-mono-mp3", "audio-24khz-kbitrate-mono-mp3", "audio-2x4khz-48kbitrate-mono-mp3",
        "audio-24khz-48kbitrate-mono-mp3-extra", "audio-7khz-48kbitrate-mono-mp3", "",
    ])
    func otherNamesAreNotStreamable(name: String) {
        #expect(MP3StreamFormat(azureOutputFormat: name) == nil)
    }

    @Test func combinationsThatNeedPaddingFramesAreRefused() {
        #expect(MP3StreamFormat(sampleRate: 44_100, bitRate: 128_000) == nil)
        #expect(MP3StreamFormat(sampleRate: 22_050, bitRate: 48_000) == nil)
        #expect(MP3StreamFormat(sampleRate: 24_000, bitRate: 0) == nil)
        #expect(MP3StreamFormat(sampleRate: 24_000, bitRate: 48_001) == nil)
        #expect(MP3StreamFormat(sampleRate: 25_000, bitRate: 48_000) == nil)
        #expect(MP3StreamFormat(sampleRate: 24_000, bitRate: 48_000) == .azureDefault)
    }

    @Test func onlyWholeFramesCount() {
        let format = MP3StreamFormat.azureDefault
        #expect(format.frameCount(inBytes: 0) == 0)
        #expect(format.frameCount(inBytes: 143) == 0)
        #expect(format.frameCount(inBytes: 144) == 1)
        #expect(format.frameCount(inBytes: 6_000) == 41)
        #expect(format.frameCount(inBytes: -10) == 0)
        #expect(format.duration(ofBytes: 143) == 0)
        #expect(abs(format.duration(ofBytes: 6_000) - 0.984) < 1e-12)
        #expect(abs(format.duration(ofBytes: 720) - 0.120) < 1e-12)
        #expect(format.canonicalSampleCount(inBytes: 6_000) == 41 * 576)
    }

    @Test func cutsLandOnFrameBoundariesAtOrBeforeTheTime() {
        let format = MP3StreamFormat.azureDefault
        #expect(format.byteCount(keepingSeconds: 0) == 0)
        #expect(format.byteCount(keepingSeconds: -3) == 0)
        #expect(format.byteCount(keepingSeconds: .nan) == 0)
        #expect(format.byteCount(keepingSeconds: 0.023) == 0)
        #expect(format.byteCount(keepingSeconds: 0.024) == 144)
        #expect(format.byteCount(keepingSeconds: 1) == 41 * 144)
        // A time that is exactly a frame boundary keeps the frame that ends there, for
        // every frame of ten minutes of audio (no drift from binary fractions).
        for frames in 0...25_000 {
            let bytes = format.byteCount(keepingSeconds: Double(frames) * format.frameDuration)
            #expect(bytes == frames * 144)
            #expect(bytes % format.bytesPerFrame == 0)
        }
        // And it is the inverse of `duration(ofBytes:)`.
        for bytes in stride(from: 0, through: 144 * 5_000, by: 144 * 7) {
            #expect(format.byteCount(keepingSeconds: format.duration(ofBytes: bytes)) == bytes)
        }
    }

    @Test func resampledStreamsCountCanonicalSamples() throws {
        let low = try #require(MP3StreamFormat(sampleRate: 16_000, bitRate: 32_000))
        let high = try #require(MP3StreamFormat(sampleRate: 48_000, bitRate: 96_000))
        // A 36 ms frame at 16 kHz and a 24 ms frame at 48 kHz, in 24 kHz samples.
        #expect(low.frameDuration == 0.036)
        #expect(low.canonicalSampleCount(inBytes: low.bytesPerFrame) == 864)
        #expect(high.frameDuration == 0.024)
        #expect(high.canonicalSampleCount(inBytes: high.bytesPerFrame) == 576)
        #expect(high.canonicalSampleCount(inBytes: high.bytesPerSecond * 10) == CanonicalAudio.sampleRate * 10 / 576 * 576)
    }
}

@Suite struct SpeechLevelTests {
    /// A tone of the given peak amplitude: its RMS is the peak over the square root of 2.
    static func tone(peak: Float, samples: Int) -> [Float] {
        (0..<samples).map { peak * Float(sin(2 * Double.pi * 200 * Double($0) / 24_000)) }
    }

    @Test func levelIsTheRMSOfTheSpeechInDBFS() throws {
        #expect(abs(try #require(SpeechLevelMeter.level(of: [Float](repeating: 1, count: 4_800)))) < 1e-9)
        #expect(abs(try #require(SpeechLevelMeter.level(of: [Float](repeating: 0.1, count: 4_800))) + 20) < 1e-5)
        let level = try #require(SpeechLevelMeter.level(of: Self.tone(peak: 0.5, samples: 24_000)))
        #expect(abs(level - (20 * log10(0.5) - 10 * log10(2))) < 0.01)
    }

    /// Pauses between sentences and the padding at the end do not pull the level down.
    @Test func silenceDoesNotCount() throws {
        let speech = Self.tone(peak: 0.5, samples: 24_000)
        let pause = [Float](repeating: 0, count: 24_000)
        let hiss = [Float](repeating: 0.001, count: 24_000)
        let alone = try #require(SpeechLevelMeter.level(of: speech))
        #expect(abs(try #require(SpeechLevelMeter.level(of: pause + speech + hiss + speech + pause)) - alone) < 1e-9)
        #expect(SpeechLevelMeter.level(of: pause) == nil)
        // -60 dBFS is under the threshold of the "silent audio" verdict.
        #expect(SpeechLevelMeter.level(of: hiss) == nil)
        #expect(SpeechLevelMeter.level(of: []) == nil)
        // Less than one 20 ms window measures nothing.
        #expect(SpeechLevelMeter.level(of: [Float](repeating: 1, count: 479)) == nil)
        #expect(SpeechLevelMeter.windowSamples == 480)
    }

    /// The analysis pass feeds whatever chunks the decoder hands it.
    @Test func chunkingDoesNotChangeTheLevel() {
        let samples = Self.tone(peak: 0.3, samples: 10_000) + [Float](repeating: 0, count: 5_000) + Self.tone(peak: 0.7, samples: 9_001)
        let whole = SpeechLevelMeter.level(of: samples)
        for size in [1, 7, 479, 480, 481, 576, 4_096] {
            var meter = SpeechLevelMeter()
            var start = 0
            while start < samples.count {
                let end = min(samples.count, start + size)
                meter.add(Array(samples[start..<end]))
                start = end
            }
            #expect(meter.levelDBFS == whole)
        }
    }

    @Test func gainBringsOneVoiceToTheLevelOfTheOther() {
        #expect(SpeechLevelMeter.gain(from: -20, to: -20) == 1)
        #expect(abs(SpeechLevelMeter.gain(from: -26, to: -20) - 1.9953) < 0.001)
        #expect(abs(SpeechLevelMeter.gain(from: -14, to: -20) - 0.5012) < 0.001)
        // Never more than 12 dB either way, and nothing at all without both figures.
        #expect(SpeechLevelMeter.gain(from: -60, to: -20) == 4)
        #expect(SpeechLevelMeter.gain(from: -3, to: -40) == 0.25)
        #expect(SpeechLevelMeter.gain(from: nil, to: -20) == 1)
        #expect(SpeechLevelMeter.gain(from: -20, to: nil) == 1)
        #expect(SpeechLevelMeter.gain(from: -.infinity, to: -20) == 1)
    }
}

@Suite struct DateSourceTests {
    @Test func manualClockMovesOnlyWhenTold() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = ManualDateSource(start)
        let source: any DateSource = clock
        #expect(source.now() == start)
        clock.advance(by: 90)
        #expect(source.now() == start.addingTimeInterval(90))
        // A wall clock can be set back.
        clock.set(start.addingTimeInterval(-3_600))
        #expect(source.now() == start.addingTimeInterval(-3_600))
        #expect(abs(SystemDateSource().now().timeIntervalSinceNow) < 5)
    }
}
