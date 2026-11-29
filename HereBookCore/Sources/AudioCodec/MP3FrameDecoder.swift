import AVFAudio
import Foundation

/// The system's MP3 decoder, fed one frame at a time: mono samples at the stream's own rate.
///
/// Owned by `MP3StreamDecoder`. Measured (docs/spikes/streaming-decode.md): fed this way
/// the decoder gives exactly the samples of a whole-file decode at the same indices. It
/// keeps the last 529 samples back until the next frame or the end. It drops a frame it
/// cannot decode, the first one included, up to three in a row; a dropped frame is
/// replaced by silence here so that every frame still stands for `samplesPerFrame` samples
/// and positions after it stay where they belong. At the fourth such frame in a row the
/// decoder reports bad data, which ends the decode with `MP3DecodeError.decoderFailed`.
final class MP3FrameDecoder {
    let samplesPerFrame: Int
    private let converter: AVAudioConverter
    private let input: AVAudioCompressedBuffer
    private let output: AVAudioPCMBuffer
    /// Samples the decoder keeps back until the next frame or the end, as its first output
    /// showed (a frame less what it gave); nil until it gave one.
    private var keptBack: Int?
    /// Frames fed.
    private var frameCount = 0
    /// Samples given out, silence included.
    private var sampleCount = 0

    init(header: MP3FrameHeader) throws(MP3DecodeError) {
        var description = AudioStreamBasicDescription(
            mSampleRate: Double(header.sampleRate), mFormatID: kAudioFormatMPEGLayer3, mFormatFlags: 0,
            mBytesPerPacket: 0, mFramesPerPacket: UInt32(header.samplesPerFrame), mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(header.channelCount), mBitsPerChannel: 0, mReserved: 0)
        guard let compressed = AVAudioFormat(streamDescription: &description),
              let pcm = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: Double(header.sampleRate),
                channels: AVAudioChannelCount(header.channelCount), interleaved: false),
              let converter = AVAudioConverter(from: compressed, to: pcm),
              // Room for the frame, and at the end for the samples the decoder kept back.
              let output = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(header.samplesPerFrame * 4))
        else { throw .unsupportedStream }
        self.converter = converter
        self.output = output
        // The longest Layer III frame (MPEG-1, 320 kbit/s at 32 kHz) is 1,441 bytes.
        input = AVAudioCompressedBuffer(format: compressed, packetCapacity: 1, maximumPacketSize: 2_048)
        samplesPerFrame = header.samplesPerFrame
    }

    /// The samples that are ready after this frame.
    func decode(_ frame: Data) throws(MP3DecodeError) -> [Float] {
        guard frame.count <= Int(input.byteCapacity), let descriptions = input.packetDescriptions else {
            throw .unsupportedStream
        }
        frame.copyBytes(to: input.data.assumingMemoryBound(to: UInt8.self), count: frame.count)
        input.byteLength = UInt32(frame.count)
        input.packetCount = 1
        descriptions[0] = AudioStreamPacketDescription(
            mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(frame.count))

        let samples = try convert(feeding: true)
        frameCount += 1
        if keptBack == nil, !samples.isEmpty { keptBack = max(samplesPerFrame - samples.count, 0) }
        // Dropped before anything was decoded: how much silence that is worth is known once
        // the first output shows what the decoder keeps back.
        guard let keptBack else { return [] }
        return filled(samples, upTo: frameCount * samplesPerFrame - keptBack)
    }

    /// The samples the decoder kept back. Nothing may be decoded after this.
    func finish() throws(MP3DecodeError) -> [Float] {
        filled(try convert(feeding: false), upTo: frameCount * samplesPerFrame)
    }

    /// `samples` followed by the silence that brings everything given out so far to
    /// `total`: the place of the frames the decoder dropped. (Samples and silence come
    /// together only in the decoder's first output, which is itself silence.)
    private func filled(_ samples: [Float], upTo total: Int) -> [Float] {
        let missing = max(total - sampleCount - samples.count, 0)
        sampleCount += samples.count + missing
        return missing == 0 ? samples : samples + [Float](repeating: 0, count: missing)
    }

    /// One pass through the converter: with the frame in `input`, or with the news that
    /// the stream is over.
    private func convert(feeding: Bool) throws(MP3DecodeError) -> [Float] {
        let input = input
        var hasFed = !feeding
        var failure: NSError?
        output.frameLength = 0
        let status = converter.convert(to: output, error: &failure) { _, inputStatus in
            if hasFed {
                inputStatus.pointee = feeding ? .noDataNow : .endOfStream
                return nil
            }
            hasFed = true
            inputStatus.pointee = .haveData
            return input
        }
        if status == .error { throw .decoderFailed(code: failure?.code ?? 0) }
        return mixedToMono()
    }

    private func mixedToMono() -> [Float] {
        let count = Int(output.frameLength)
        guard count > 0, let channels = output.floatChannelData else { return [] }
        let channelCount = Int(output.format.channelCount)
        var samples = Array(UnsafeBufferPointer(start: channels[0], count: count))
        guard channelCount > 1 else { return samples }
        for channel in 1..<channelCount {
            let other = UnsafeBufferPointer(start: channels[channel], count: count)
            for index in 0..<count { samples[index] += other[index] }
        }
        let scale = 1 / Float(channelCount)
        return samples.map { $0 * scale }
    }
}
