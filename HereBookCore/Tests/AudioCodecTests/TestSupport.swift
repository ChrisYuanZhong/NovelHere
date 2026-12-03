import AVFAudio
import CoreModel
import Foundation
import ListeningContracts
import TTSPlanning
@testable import AudioCodec

/// The one response that is part of the repository: 80 characters of Lu Xun's 故乡 (public
/// domain) spoken by Azure, 674 frames of 144 bytes, 16.176 s.
enum Fixture {
    static let mp3: Data = load("A_80_run1", "mp3")
    static let text: String = String(decoding: load("A_80_run1", "txt"), as: UTF8.self)

    static let frameLength = 144
    static let samplesPerFrame = 576
    static var frameCount: Int { mp3.count / frameLength }

    /// The whole-file decode, made once.
    static let reference: [Float] = wholeFileDecode(mp3)

    private static func load(_ name: String, _ ext: String) -> Data {
        guard let url = Bundle.module.url(forResource: "Fixtures", withExtension: nil)?
            .appendingPathComponent("\(name).\(ext)"), let data = try? Data(contentsOf: url) else {
            fatalError("fixture \(name).\(ext) is missing from the test bundle")
        }
        return data
    }
}

/// The responses kept from M0 spike a. They are not in the repository (gitignored, or in
/// /tmp); tests that need them are skipped where they are absent.
enum SpikeAudio {
    static let names = [
        "A_80_run1", "A_80_run2", "A_300_run1", "A_300_run2", "A_700_run1", "A_1000_run1",
        "B_escaped_run1", "B_punctuation_run1", "B_single_run1",
    ]

    static let directory: URL? = {
        // <repository>/HereBookCore/Tests/<target>/<this file>
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let candidates = [
            repository.appendingPathComponent("TestFixtures/local/spike-audio"),
            URL(fileURLWithPath: "/tmp/hb_spike_audio"),
        ]
        return candidates.first { directory in
            names.allSatisfy { FileManager.default.isReadableFile(atPath: directory.appendingPathComponent("\($0).mp3").path) }
        }
    }()

    static var isAvailable: Bool { directory != nil }

    static func mp3(_ name: String) throws -> Data {
        try Data(contentsOf: directory!.appendingPathComponent("\(name).mp3"))
    }

    static func text(_ name: String) throws -> String {
        String(decoding: try Data(contentsOf: directory!.appendingPathComponent("\(name).txt")), as: UTF8.self)
    }
}

/// The system's whole-file decode (`AVAudioFile`): what the streaming path is compared with.
func wholeFileDecode(_ mp3: Data) -> [Float] {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("herebook-codec-\(UUID().uuidString).mp3")
    defer { try? FileManager.default.removeItem(at: url) }
    do {
        try mp3.write(to: url)
        let file = try AVAudioFile(forReading: url)
        guard file.length > 0 else { return [] }
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    } catch {
        fatalError("whole-file decode failed: \(error)")
    }
}

/// `samples` at `rate` converted to the canonical rate by the system in one call.
func wholeResample(_ samples: [Float], from rate: Double) -> [Float] {
    let inputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
    let outputFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: Double(CanonicalAudio.sampleRate), channels: 1, interleaved: false)!
    let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(samples.count))!
    samples.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
    input.frameLength = AVAudioFrameCount(samples.count)
    let capacity = Int(Double(samples.count) * Double(CanonicalAudio.sampleRate) / rate) + 4_096
    let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(capacity))!
    let converter = AVAudioConverter(from: inputFormat, to: outputFormat)!
    var hasFed = false
    let status = converter.convert(to: output, error: nil) { _, inputStatus in
        inputStatus.pointee = hasFed ? .endOfStream : .haveData
        defer { hasFed = true }
        return hasFed ? nil : input
    }
    precondition(status != .error, "the reference conversion failed")
    return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
}

/// `mp3` through the streaming decoder in blocks of `blockSize` bytes.
func streamDecode(_ mp3: Data, blockSize: Int) throws -> [Float] {
    try streamDecodeBlocks(mp3, blockSize: blockSize).flatMap { $0 }
}

/// The same, keeping what each block made ready (the last entry is what `finish` gave).
func streamDecodeBlocks(_ mp3: Data, blockSize: Int) throws -> [[Float]] {
    let decoder = MP3StreamDecoder()
    var blocks: [[Float]] = []
    var offset = 0
    while offset < mp3.count {
        let end = min(mp3.count, offset + blockSize)
        blocks.append(try decoder.decode(mp3.subdata(in: offset..<end)))
        offset = end
    }
    blocks.append(try decoder.finish())
    return blocks
}

/// Everything a source has, pulled `maxSamples` at a time, with the contract checked on
/// the way: chunks are never empty, never longer than asked, and follow each other.
func drain(_ source: any PCMSource, maxSamples: Int = 4_800) async throws -> PCMChunk {
    var first: Int?
    var samples: [Float] = []
    while let chunk = try await source.next(maxSamples: maxSamples) {
        precondition(!chunk.isEmpty && chunk.samples.count <= maxSamples, "a chunk has 1...maxSamples samples")
        precondition(first == nil || chunk.startSample == first! + samples.count, "chunks are contiguous")
        first = first ?? chunk.startSample
        samples.append(contentsOf: chunk.samples)
    }
    return PCMChunk(startSample: first ?? 0, samples: samples)
}

/// Bytes that look like nothing: a fixed pseudo-random sequence without 0xFF, so that no
/// frame header can be found in them whatever the seed.
func noise(count: Int, seed: UInt64 = 0x9E37_79B9_7F4A_7C15) -> Data {
    var state = seed
    return Data((0..<count).map { _ in
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return UInt8(truncatingIfNeeded: state >> 33) & 0x7F
    })
}

/// A byte source that grows, as a response that is still arriving does. The reference
/// conformer of `ListeningContractsTests`, with a count of what was read.
actor GrowingBytes: PieceByteSource {
    private var data = Data()
    private var ended = false
    private var broken = false
    private var removed = false
    private var waiters: [UInt64: CheckedContinuation<Void, Never>] = [:]
    private var lastWaiter: UInt64 = 0
    /// Bytes handed to readers, counting a byte again when it is read again.
    private(set) var bytesRead = 0

    init(_ data: Data = Data(), ended: Bool = false) {
        self.data = data
        self.ended = ended
    }

    /// Readers suspended at the end of the bytes right now.
    var waitingReaders: Int { waiters.count }

    func append(_ more: Data) {
        data.append(more)
        wakeAll()
    }

    func end() {
        ended = true
        wakeAll()
    }

    /// The transfer broke: a read at the end throws `PieceReadError.broken`.
    func breakOff() {
        ended = true
        broken = true
        wakeAll()
    }

    func remove() {
        removed = true
        ended = true
        wakeAll()
    }

    private func wakeAll() {
        let waiting = waiters
        waiters = [:]
        for waiter in waiting.values { waiter.resume() }
    }

    private func wake(_ id: UInt64) {
        waiters.removeValue(forKey: id)?.resume()
    }

    /// Returns when something changed or the waiting task was canceled.
    private func waitForChange() async {
        lastWaiter += 1
        let id = lastWaiter
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // The handler found nothing to wake if it ran before this point.
                if Task.isCancelled { continuation.resume() } else { waiters[id] = continuation }
            }
        } onCancel: {
            Task { await self.wake(id) }
        }
    }

    func read(at offset: Int, maxLength: Int) async throws -> Data {
        while true {
            try Task.checkCancellation()
            if removed { throw PieceReadError.removed }
            if offset < data.count {
                let part = data.subdata(in: offset..<min(data.count, offset + max(maxLength, 1)))
                bytesRead += part.count
                return part
            }
            if broken { throw PieceReadError.broken }
            if ended { return Data() }
            await waitForChange()
        }
    }

    func progress() async -> PieceByteProgress {
        PieceByteProgress(availableBytes: data.count, hasEnded: ended)
    }
}

/// Polls until `condition` holds; false after about two seconds.
func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<400 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return false
}

/// The sentences of `text` as the app would send them: the real splitter and the built-in
/// text rules, paragraphs at "\n".
func alignmentSentences(for text: String) -> [AlignmentSentence] {
    let sentences = TTSTextPipeline().prepare(SentenceSplitter().sentences(in: text), in: text).filter { !$0.isSkipped }
    return sentences.enumerated().map { index, sentence in
        let next = index + 1 < sentences.count ? sentences[index + 1] : nil
        return AlignmentSentence(
            ttsText: sentence.ttsText,
            endsParagraph: next.map { $0.sentence.paragraphIndex != sentence.sentence.paragraphIndex } ?? false)
    }
}
