import AVFAudio
import Foundation
import ListeningContracts
import Testing
@testable import Playback

/// The on-device voices, against the voices this machine really has. Tests that need one
/// are skipped where none is installed (a bare CI machine). They stay in the default run:
/// only a real voice shows whether the buffer callback traps on the system's thread.
/// What a voice might do and an installed one does not (deliver nothing, stop in the
/// middle, Int16) is in `SpeechRenderSessionTests`, with a scripted voice.
@Suite struct SystemVoiceProviderTests {
    /// A voice to render with: a compact one when there is one (the tier every device
    /// has), else whatever comes first that is not a novelty.
    static let voice: LocalVoice? = {
        let voices = AVSpeechSynthesisVoice.speechVoices().map(LocalVoice.init)
        return voices.first { $0.quality == .compact && !$0.isNovelty && $0.language.hasPrefix("en") }
            ?? voices.first { !$0.isNovelty }
    }()

    static let sentence = "The lamp on the table was still warm."

    @Test func everyInstalledVoiceIsListedAsTheSystemReportsIt() async {
        let listed = await SystemVoiceProvider().installedVoices()
        let system = AVSpeechSynthesisVoice.speechVoices()
        #expect(listed.map(\.id) == system.map(\.identifier))
        #expect(listed.map(\.name) == system.map(\.name))
        #expect(listed.map(\.language) == system.map(\.language))
        #expect(Set(listed.map(\.id)).count == listed.count)
    }

    @Test func tiersAndNoveltyComeFromQualityTraitsAndTheIdentifierShape() {
        typealias Quality = LocalVoice.Quality
        #expect(Quality(.default, identifier: "com.apple.voice.compact.zh-CN.Tingting") == .compact)
        #expect(Quality(.default, identifier: "com.apple.voice.super-compact.en-US.Samantha") == .superCompact)
        #expect(Quality(.enhanced, identifier: "com.apple.voice.enhanced.zh-CN.Tingting") == .enhanced)
        #expect(Quality(.premium, identifier: "com.apple.voice.premium.zh-CN.Lilian") == .premium)
        // The super-compact shape only splits the lowest tier.
        #expect(Quality(.premium, identifier: "x.super-compact.y") == .premium)
        #expect(VoiceIdentifierShape.isEloquence("com.apple.eloquence.zh-CN.Flo"))
        #expect(!VoiceIdentifierShape.isEloquence("com.apple.voice.compact.zh-CN.Tingting"))
        // Eloquence is the lowest tier whatever the system says of it.
        #expect(Quality(.default, identifier: "com.apple.eloquence.zh-CN.Flo") == .superCompact)
        #expect(Quality(.enhanced, identifier: "com.apple.eloquence.en-US.Rocko") == .superCompact)
    }

    @Test func eloquenceAndNoveltyVoicesAreFlagged() async {
        for voice in await SystemVoiceProvider().installedVoices() {
            if voice.id.hasPrefix("com.apple.eloquence.") {
                #expect(voice.isNovelty && voice.quality == .superCompact, "\(voice.id)")
            }
            if voice.id.hasPrefix("com.apple.speech.synthesis.voice.") { #expect(voice.isNovelty, "\(voice.id)") }
            if voice.id.contains(".compact.") { #expect(!voice.isNovelty && voice.quality == .compact, "\(voice.id)") }
        }
    }

    /// The old Mac voices carry no novelty trait unless they are one (Fred is not), and are
    /// never chosen automatically all the same (PLAN 6.8); so are the Eloquence voices.
    @Test func oldMacAndEloquenceVoicesAreNoveltiesWhateverTheirTraits() {
        #expect(LocalVoice.isNovelty(identifier: "com.apple.speech.synthesis.voice.Fred", traits: []))
        #expect(LocalVoice.isNovelty(identifier: "com.apple.speech.synthesis.voice.Zarvox", traits: .isNoveltyVoice))
        #expect(LocalVoice.isNovelty(identifier: "com.apple.eloquence.en-US.Eddy", traits: []))
        #expect(!LocalVoice.isNovelty(identifier: "com.apple.voice.compact.en-US.Samantha", traits: []))
        #expect(!LocalVoice.isNovelty(identifier: "com.apple.voice.super-compact.en-GB.Daniel", traits: []))
        #expect(!LocalVoice.isNovelty(identifier: "com.apple.voice.premium.zh-CN.Lilian", traits: []))
        #expect(LocalVoice.isNovelty(identifier: "x.y", traits: .isNoveltyVoice))
    }

    @Test(.enabled(if: voice != nil, "no system voice installed"))
    func aRealVoiceRendersOneSentenceAsCanonicalPCM() async throws {
        let voice = try #require(Self.voice)
        let speech = try await SystemVoiceProvider().render(Self.sentence, voiceID: voice.id)
        #expect(speech.startSample == 0)
        // Eight words at a normal rate: more than a second, far less than half a minute.
        #expect(speech.duration > 1 && speech.duration < 30, "\(speech.duration) s")
        // It is speech, not silence, and it is inside the canonical range.
        let level = try #require(SpeechLevelMeter.level(of: speech.samples))
        #expect(level > -40 && level < 0, "\(level) dBFS")
        #expect(speech.samples.allSatisfy { $0.isFinite && abs($0) <= 1.5 })
    }

    /// The listening speed is the utterance's rate (design-2 §1.9): the voice speaks
    /// faster, the renderer plays at 1x.
    @Test(.enabled(if: voice != nil, "no system voice installed"))
    func aRenderAtAHigherSpeedIsShorter() async throws {
        let voice = try #require(Self.voice)
        let provider = SystemVoiceProvider()
        let normal = try await provider.render(Self.sentence, voiceID: voice.id, rate: 1)
        let fast = try await provider.render(Self.sentence, voiceID: voice.id, rate: provider.maximumRate)
        #expect(fast.duration < normal.duration * 0.85, "\(fast.duration) s at \(provider.maximumRate)x, \(normal.duration) s at 1x")
        // `render(_:voiceID:)` is 1x.
        let plain = try await provider.render(Self.sentence, voiceID: voice.id)
        #expect(abs(plain.duration - normal.duration) < 0.25 * normal.duration)
    }

    @Test(.enabled(if: voice != nil, "no system voice installed"))
    func overlappingRendersAreIndependent() async throws {
        let voice = try #require(Self.voice)
        let provider = SystemVoiceProvider()
        async let first = provider.render(Self.sentence, voiceID: voice.id)
        async let second = provider.render("Short.", voiceID: voice.id)
        let (long, short) = try await (first, second)
        #expect(long.samples.count > short.samples.count)
        // The same sentence again gives the same audio: nothing leaked between the calls.
        let again = try await provider.render(Self.sentence, voiceID: voice.id)
        #expect(again.samples.count == long.samples.count)
    }

    /// The system would give no callback at all; with a watchdog of ten minutes, a render
    /// that asked a voice would outlast the test's time limit.
    @Test(.timeLimit(.minutes(1)), arguments: ["", " \n", "……！？", "——"])
    func textWithNothingToSayIsRefusedAtOnce(text: String) async {
        let provider = SystemVoiceProvider(watchdogSeconds: 600)
        let voiceID = Self.voice?.id ?? "com.example.voice.removed"
        await #expect(throws: LocalVoiceError.nothingToSay) { try await provider.render(text, voiceID: voiceID) }
    }

    @Test func anUnknownIdentifierIsNotInstalled() async {
        await #expect(throws: LocalVoiceError.voiceNotInstalled) {
            try await SystemVoiceProvider().render(Self.sentence, voiceID: "com.example.voice.removed")
        }
    }

    @Test(.enabled(if: voice != nil, "no system voice installed"))
    func cancelingTheCallerStopsARealRender() async throws {
        let voice = try #require(Self.voice)
        // Long enough to be canceled while the voice is at work or before its first
        // buffer; either way the render must end at once and leave the voice usable.
        let text = Array(repeating: Self.sentence, count: 12).joined(separator: " ")
        let render = Task { try await SystemVoiceProvider().render(text, voiceID: voice.id) }
        try await Task.sleep(for: .milliseconds(20))
        let started = ContinuousClock.now
        render.cancel()
        await #expect(throws: CancellationError.self) { try await render.value }
        #expect(ContinuousClock.now - started < .seconds(2))
        let speech = try await SystemVoiceProvider().render("Short.", voiceID: voice.id)
        #expect(!speech.isEmpty)
    }
}

@Suite struct SpeechBufferConverterTests {
    static func buffer(sampleRate: Double, int16: Bool, sine frequency: Double, seconds: Double) throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(
            commonFormat: int16 ? .pcmFormatInt16 : .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false))
        let count = Int(sampleRate * seconds)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
        buffer.frameLength = AVAudioFrameCount(count)
        for index in 0..<count {
            let value = 0.5 * sin(2 * Double.pi * frequency * Double(index) / sampleRate)
            if int16 {
                buffer.int16ChannelData?[0][index] = Int16(value * 32_767)
            } else {
                buffer.floatChannelData?[0][index] = Float(value)
            }
        }
        return buffer
    }

    static func rms(_ samples: ArraySlice<Float>) -> Double {
        (samples.reduce(0) { $0 + Double($1) * Double($1) } / Double(max(samples.count, 1))).squareRoot()
    }

    @Test(arguments: [(22_050.0, false), (22_050.0, true), (16_000.0, false), (48_000.0, true)])
    func otherRatesAndInt16BecomeCanonicalAudioOfTheSameLengthAndLevel(sampleRate: Double, int16: Bool) throws {
        let converter = try #require(SpeechBufferConverter())
        var samples: [Float] = []
        // An utterance arrives in many small buffers; here one second in ten.
        for _ in 0..<10 {
            samples += converter.convert(try Self.buffer(sampleRate: sampleRate, int16: int16, sine: 300, seconds: 0.1))
        }
        samples += converter.finish()
        #expect(abs(samples.count - CanonicalAudio.sampleRate) <= 64, "\(samples.count) samples")
        // A sine of amplitude 0.5 has an RMS of 0.354; the ends are the resampler's ramp.
        #expect(abs(Self.rms(samples[2_400..<21_600]) - 0.3536) < 0.01)
    }

    @Test func canonicalBuffersPassThroughUnchanged() throws {
        let converter = try #require(SpeechBufferConverter())
        let buffer = try Self.buffer(sampleRate: 24_000, int16: false, sine: 300, seconds: 0.05)
        let expected = Array(UnsafeBufferPointer(start: buffer.floatChannelData?[0], count: Int(buffer.frameLength)))
        #expect(converter.convert(buffer) == expected)
        #expect(converter.finish().isEmpty)
    }
}
