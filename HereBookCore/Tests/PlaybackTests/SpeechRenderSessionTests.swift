import AVFAudio
import Foundation
import ListeningContracts
import Synchronization
import Testing
@testable import Playback

/// A voice that does what the test says: delivers these buffers, on the main thread as
/// the system does, with these waits in between, and no more.
final class ScriptedSpeechWriter: SpeechWriter {
    enum Step: Sendable {
        /// `seconds` of a 300 Hz sine in the given format.
        case audio(sampleRate: Double, int16: Bool, seconds: Double)
        /// The buffer without frames that ends an utterance.
        case endMarker
        case wait(Duration)
    }

    /// The callback is not `Sendable`; it is only ever called on the main actor.
    private struct Delivery: @unchecked Sendable {
        let callback: AVSpeechSynthesizer.BufferCallback
    }

    private let script: [Step]
    private let stops = Mutex(0)
    private let delivered = Mutex(0)

    init(_ script: [Step]) {
        self.script = script
    }

    var stopCount: Int { stops.withLock { $0 } }
    /// Buffers handed to the callback so far, also after the session ended.
    var deliveredCount: Int { delivered.withLock { $0 } }

    func write(to deliver: @escaping AVSpeechSynthesizer.BufferCallback) {
        let delivery = Delivery(callback: deliver)
        Task { @MainActor [self] in
            for step in script {
                switch step {
                case .audio(let sampleRate, let int16, let seconds):
                    guard let buffer = try? SpeechBufferConverterTests.buffer(
                        sampleRate: sampleRate, int16: int16, sine: 300, seconds: seconds)
                    else { continue }
                    delivery.callback(buffer)
                    self.delivered.withLock { $0 += 1 }
                case .endMarker:
                    guard let format = AVAudioFormat(standardFormatWithSampleRate: 22_050, channels: 1),
                          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16)
                    else { continue }
                    delivery.callback(buffer)
                    self.delivered.withLock { $0 += 1 }
                case .wait(let duration):
                    try? await Task.sleep(for: duration)
                }
            }
        }
    }

    func stop() {
        stops.withLock { $0 += 1 }
    }
}

/// One render against a scripted voice: what ends it, and with what. One test at a time:
/// one holds the main thread, where the scripted voice delivers, and the others' timing
/// would be held with it.
@Suite(.serialized) struct SpeechRenderSessionTests {
    typealias Step = ScriptedSpeechWriter.Step

    static func render(_ script: [Step], watchdog: Duration = .seconds(5)) async throws -> (PCMChunk, ScriptedSpeechWriter) {
        let writer = ScriptedSpeechWriter(script)
        return (try await SpeechRenderSession(writer: writer).run(watchdog: watchdog), writer)
    }

    @Test(arguments: [(22_050.0, false), (22_050.0, true), (16_000.0, false), (24_000.0, false), (48_000.0, true)])
    func whateverFormatTheVoiceDeliversBecomesOneCanonicalChunk(sampleRate: Double, int16: Bool) async throws {
        // Half a second in five buffers, then the end marker.
        let audio = [Step](repeating: .audio(sampleRate: sampleRate, int16: int16, seconds: 0.1), count: 5)
        let (speech, writer) = try await Self.render(audio + [.endMarker])
        #expect(speech.startSample == 0)
        #expect(abs(speech.samples.count - CanonicalAudio.sampleRate / 2) <= 64, "\(speech.samples.count) samples")
        // A sine of amplitude 0.5: an RMS of 0.354.
        #expect(abs(SpeechBufferConverterTests.rms(speech.samples[1_200..<10_800]) - 0.3536) < 0.01)
        // The session lets go of the voice when it is over.
        #expect(writer.stopCount == 1)
    }

    @Test func anUtteranceThatEndsWithoutAudioProducedNoAudio() async throws {
        let started = ContinuousClock.now
        await #expect(throws: LocalVoiceError.producedNoAudio) {
            _ = try await Self.render([.endMarker], watchdog: .seconds(30))
        }
        // The end marker says so: nobody waits for the watchdog.
        #expect(ContinuousClock.now - started < .seconds(2))
    }

    @Test func aVoiceThatNeverCallsBackEndsWithTheWatchdog() async throws {
        let writer = ScriptedSpeechWriter([])
        let started = ContinuousClock.now
        await #expect(throws: LocalVoiceError.producedNoAudio) {
            _ = try await SpeechRenderSession(writer: writer).run(watchdog: .milliseconds(100))
        }
        let waited = ContinuousClock.now - started
        #expect(waited >= .milliseconds(100) && waited < .seconds(2), "\(waited)")
        #expect(writer.stopCount == 1)
    }

    @Test func aVoiceThatStopsInTheMiddleEndsWithTheWatchdogAndItsAudioIsDropped() async throws {
        // Audio, then nothing: no end marker ever comes.
        let writer = ScriptedSpeechWriter([
            .audio(sampleRate: 22_050, int16: false, seconds: 0.1),
            .audio(sampleRate: 22_050, int16: false, seconds: 0.1),
        ])
        let started = ContinuousClock.now
        await #expect(throws: LocalVoiceError.producedNoAudio) {
            _ = try await SpeechRenderSession(writer: writer).run(watchdog: .milliseconds(150))
        }
        #expect(writer.deliveredCount == 2)
        #expect(ContinuousClock.now - started < .seconds(2))
        #expect(writer.stopCount == 1)
    }

    @Test func aSlowVoiceIsNotCutShortWhileItKeepsDelivering() async throws {
        // Every gap is shorter than the watchdog period; the whole utterance is longer.
        // (A wide margin between the two: the scripted voice shares the main thread and the
        // machine with every other test.)
        var script: [Step] = []
        for _ in 0..<20 {
            script += [.audio(sampleRate: 22_050, int16: false, seconds: 0.05), .wait(.milliseconds(40))]
        }
        let (speech, _) = try await Self.render(script + [.endMarker], watchdog: .milliseconds(600))
        #expect(abs(speech.samples.count - 24_000) <= 64, "\(speech.samples.count) samples")
    }

    @Test func aMainThreadHeldUpLongerThanTheWatchdogDoesNotFailTheVoice() async throws {
        // The voice has its audio at once, but delivers on the main thread, which something
        // else holds for six watchdog periods (in the simulator: a shader compiled during
        // a reader's first scroll). Short, as the whole test process shares that thread.
        await withCheckedContinuation { (held: CheckedContinuation<Void, Never>) in
            Task { @MainActor in
                held.resume()
                Self.block(seconds: 0.3)
            }
        }
        let started = ContinuousClock.now
        let (speech, writer) = try await Self.render(
            [.audio(sampleRate: 22_050, int16: false, seconds: 0.1), .endMarker], watchdog: .milliseconds(50))
        #expect(abs(speech.samples.count - CanonicalAudio.sampleRate / 10) <= 64, "\(speech.samples.count) samples")
        #expect(ContinuousClock.now - started >= .milliseconds(150))
        #expect(writer.stopCount == 1)
    }

    /// Holds the calling thread.
    private static func block(seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    @Test func cancelingInTheMiddleOfAnUtteranceEndsTheRenderAndStopsTheVoice() async throws {
        let writer = ScriptedSpeechWriter([
            .audio(sampleRate: 22_050, int16: false, seconds: 0.1),
            .wait(.milliseconds(500)),
            .audio(sampleRate: 22_050, int16: false, seconds: 0.1),
            .endMarker,
        ])
        let render = Task { try await SpeechRenderSession(writer: writer).run(watchdog: .seconds(30)) }
        #expect(await eventually { writer.deliveredCount == 1 })
        render.cancel()
        await #expect(throws: CancellationError.self) { try await render.value }
        // It ended on the cancellation, not because the voice went on: that comes later.
        #expect(writer.deliveredCount == 1)
        #expect(writer.stopCount == 1)
        // What the voice still delivers afterward goes nowhere and harms nothing.
        #expect(await eventually { writer.deliveredCount == 3 })
        #expect(writer.stopCount == 1)
    }

    @Test func aCallerCanceledBeforeTheRenderNeverStartsTheVoice() async throws {
        let writer = ScriptedSpeechWriter([.audio(sampleRate: 22_050, int16: false, seconds: 0.1), .endMarker])
        let render = Task {
            // Canceled before it gets here.
            try? await Task.sleep(for: .seconds(30))
            return try await SpeechRenderSession(writer: writer).run(watchdog: .seconds(30))
        }
        render.cancel()
        await #expect(throws: CancellationError.self) { try await render.value }
        try await Task.sleep(for: .milliseconds(50))
        #expect(writer.deliveredCount == 0)
    }
}
