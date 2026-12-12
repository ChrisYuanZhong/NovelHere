import AVFAudio
import Foundation
import ListeningContracts
import Synchronization

/// One sentence being rendered by one `SpeechWriter`: collects what the voice delivers,
/// converts it, and ends exactly once (the whole sentence, an error, or a cancellation).
///
/// Made by `SystemVoiceProvider.render` per call. Everything here is outside any actor on
/// purpose: the system calls the buffer callback on the main thread from its own code, and
/// a callback closure formed inside an actor-isolated function carries an executor check
/// that traps there. State is behind a lock instead.
final class SpeechRenderSession: Sendable {
    private struct State {
        var converter = SpeechBufferConverter()
        var samples: [Float] = []
        var bufferCount = 0
        var continuation: CheckedContinuation<PCMChunk, any Error>?
        var hasEnded = false
    }

    private let writer: any SpeechWriter
    private let state = Mutex(State())

    init(writer: any SpeechWriter) {
        self.writer = writer
    }

    /// The watchdog period is counted in this many steps.
    static let watchdogSteps = 10

    /// Renders the writer's utterance to canonical PCM.
    ///
    /// Throws `LocalVoiceError.producedNoAudio` when the utterance ends without audio, and
    /// when the voice delivers nothing for a whole `watchdog` period (also in the middle:
    /// what it had delivered is then not a sentence and is dropped). Throws
    /// `CancellationError` when the calling task is canceled; the writer is stopped.
    ///
    /// The period counts only time the main thread ran. The voice delivers on the main
    /// thread, so while that thread is held up its audio waits there, however ready. A
    /// watchdog on wall time ended working voices one after another in the simulator,
    /// while a reader's first scroll held the main thread for 18 seconds (a shader being
    /// compiled), and read-aloud then waited for a voice with none left.
    func run(watchdog: Duration) async throws -> PCMChunk {
        let timer = Task { [self] in
            // Ends the render when a whole watchdog period passed without a buffer. A step
            // counts once the main thread has run after it: whatever the voice had queued
            // there by then was delivered first.
            let step = watchdog / Self.watchdogSteps
            var seen = 0
            var quietSteps = 0
            while true {
                try? await Task.sleep(for: step)
                await MainActor.run {}
                guard !Task.isCancelled else { return }
                let progress = bufferCount
                guard progress == seen else {
                    seen = progress
                    quietSteps = 0
                    continue
                }
                quietSteps += 1
                if quietSteps >= Self.watchdogSteps {
                    end(with: .failure(LocalVoiceError.producedNoAudio))
                    return
                }
            }
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                start(continuation)
            }
        } onCancel: {
            end(with: .failure(CancellationError()))
        }
    }

    /// Buffers received so far; the watchdog watches it grow.
    private var bufferCount: Int { state.withLock { $0.bufferCount } }

    /// Starts the utterance; `continuation` is resumed when the session ends. A session
    /// that was ended before (canceled early) resumes it with `CancellationError` at once.
    private func start(_ continuation: CheckedContinuation<PCMChunk, any Error>) {
        let isLive = state.withLock { state in
            guard !state.hasEnded else { return false }
            state.continuation = continuation
            return true
        }
        guard isLive else {
            continuation.resume(throwing: CancellationError())
            return
        }
        writer.write(to: Self.bufferCallback(for: self))
    }

    /// The callback handed to the writer. A static function, so the closure is formed
    /// with no isolation whatever its caller's. It does not keep the session: the session
    /// owns the writer, whose synthesizer holds the callback, and `run` keeps the session
    /// for as long as a buffer matters.
    private static func bufferCallback(for session: SpeechRenderSession) -> AVSpeechSynthesizer.BufferCallback {
        { [weak session] buffer in session?.receive(buffer) }
    }

    /// One delivery of the voice. A buffer without frames is the end of the utterance.
    private func receive(_ buffer: AVAudioBuffer) {
        guard let buffer = buffer as? AVAudioPCMBuffer else { return }
        let finished: [Float]? = state.withLock { state in
            guard !state.hasEnded else { return nil }
            state.bufferCount += 1
            guard buffer.frameLength == 0 else {
                state.samples += state.converter?.convert(buffer) ?? []
                return nil
            }
            return state.samples + (state.converter?.finish() ?? [])
        }
        guard let finished else { return }
        end(with: finished.isEmpty
            ? .failure(LocalVoiceError.producedNoAudio)
            : .success(PCMChunk(startSample: 0, samples: finished)))
    }

    /// Ends the session with `result` unless it has ended, and stops the voice then.
    private func end(with result: Result<PCMChunk, any Error>) {
        let (isFirst, continuation) = state.withLock { state in
            defer {
                state.hasEnded = true
                state.continuation = nil
                state.samples = []
            }
            return (!state.hasEnded, state.continuation)
        }
        guard isFirst else { return }
        continuation?.resume(with: result)
        writer.stop()
    }
}
