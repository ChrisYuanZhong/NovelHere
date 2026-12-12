import AVFAudio
import Foundation
import ListeningContracts

/// Turns the buffers an on-device voice delivers into canonical samples, whatever format
/// the voice uses (measured: Float32 at 22,050 Hz and at 16,000 Hz; Int16 is documented).
///
/// One per utterance. The resampler keeps its state between buffers, so the pieces join
/// without a seam; `finish` hands out its tail.
///
/// Not safe to call from two threads at once: `SpeechRenderSession`, its only user, calls
/// it under its lock, which is what the unchecked `Sendable` stands on.
final class SpeechBufferConverter: @unchecked Sendable {
    private let canonical: AVAudioFormat
    private var converter: AVAudioConverter?

    init?() {
        guard let canonical = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: Double(CanonicalAudio.sampleRate),
            channels: AVAudioChannelCount(CanonicalAudio.channelCount), interleaved: false)
        else { return nil }
        self.canonical = canonical
    }

    /// The canonical samples of `buffer`; fewer than its duration while the resampler
    /// still holds some.
    func convert(_ buffer: AVAudioPCMBuffer) -> [Float] {
        if buffer.format == canonical, let channel = buffer.floatChannelData?[0] {
            return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        }
        // A voice keeps one format for an utterance; a change would start a new converter.
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: canonical)
        }
        return run(input: buffer)
    }

    /// What the resampler still held at the end of the utterance.
    func finish() -> [Float] {
        run(input: nil)
    }

    /// Feeds `input` once (nil: the end of the stream) and collects everything that comes out.
    private func run(input: AVAudioPCMBuffer?) -> [Float] {
        guard let converter else { return [] }
        let ratio = canonical.sampleRate / converter.inputFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(input?.frameLength ?? 0) * ratio) + 1_024
        guard let output = AVAudioPCMBuffer(pcmFormat: canonical, frameCapacity: capacity) else { return [] }
        var samples: [Float] = []
        var pending = input
        while true {
            output.frameLength = 0
            let status = converter.convert(to: output, error: nil) { _, inputStatus in
                if let buffer = pending {
                    pending = nil
                    inputStatus.pointee = .haveData
                    return buffer
                }
                inputStatus.pointee = input == nil ? .endOfStream : .noDataNow
                return nil
            }
            if let channel = output.floatChannelData?[0] {
                samples += UnsafeBufferPointer(start: channel, count: Int(output.frameLength))
            }
            // `.haveData` with a full buffer means more is waiting; everything else ends it.
            guard status == .haveData, output.frameLength == output.frameCapacity else { return samples }
        }
    }
}
