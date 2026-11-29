import AVFAudio
import Foundation
import ListeningContracts

/// Mono samples at another rate to the canonical rate, with the system's sample-rate
/// converter, as a stream.
///
/// Owned by `MP3StreamDecoder` for streams that are not at 24 kHz (Azure also offers 16 and
/// 48 kHz MP3). Measured: with the converter's normal priming, output sample `n` is the
/// input at time `n / 24,000` and the output of a whole stream has exactly
/// `inputCount * 24,000 / rate` samples, however the input was cut into blocks.
final class CanonicalResampler {
    private let converter: AVAudioConverter
    private let inputFormat: AVAudioFormat
    private let output: AVAudioPCMBuffer

    private static let outputCapacity = 8_192

    init(sampleRate: Int) throws(MP3DecodeError) {
        guard let inputFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate), channels: 1, interleaved: false),
              let outputFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: Double(CanonicalAudio.sampleRate),
                channels: AVAudioChannelCount(CanonicalAudio.channelCount), interleaved: false),
              let converter = AVAudioConverter(from: inputFormat, to: outputFormat),
              let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(Self.outputCapacity))
        else { throw .unsupportedStream }
        converter.primeMethod = .normal
        self.converter = converter
        self.inputFormat = inputFormat
        self.output = output
    }

    func convert(_ samples: [Float]) throws(MP3DecodeError) -> [Float] {
        guard !samples.isEmpty else { return [] }
        guard let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = input.floatChannelData else { throw .unsupportedStream }
        samples.withUnsafeBufferPointer { channel[0].update(from: $0.baseAddress!, count: samples.count) }
        input.frameLength = AVAudioFrameCount(samples.count)
        return try run(input)
    }

    /// The samples the converter kept back. Nothing may be converted after this.
    func finish() throws(MP3DecodeError) -> [Float] {
        try run(nil)
    }

    /// Pulls output until the converter has taken `input` and has nothing more to give,
    /// or, without input, until it has emptied itself.
    private func run(_ input: AVAudioPCMBuffer?) throws(MP3DecodeError) -> [Float] {
        var samples: [Float] = []
        var hasFed = input == nil
        while true {
            var failure: NSError?
            output.frameLength = 0
            let status = converter.convert(to: output, error: &failure) { _, inputStatus in
                if hasFed {
                    inputStatus.pointee = input == nil ? .endOfStream : .noDataNow
                    return nil
                }
                hasFed = true
                inputStatus.pointee = .haveData
                return input
            }
            if status == .error { throw .decoderFailed(code: failure?.code ?? 0) }
            if let channel = output.floatChannelData, output.frameLength > 0 {
                samples.append(contentsOf: UnsafeBufferPointer(start: channel[0], count: Int(output.frameLength)))
            }
            // A full buffer means there may be more; anything less is all there is for now.
            if status == .endOfStream || Int(output.frameLength) < Self.outputCapacity { return samples }
        }
    }
}
