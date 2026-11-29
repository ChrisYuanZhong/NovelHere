import Foundation
import ListeningContracts

/// The four header bytes of one MPEG audio Layer III frame and what follows from them
/// (ISO/IEC 11172-3 and 13818-3, plus the unofficial "MPEG 2.5" low rates).
///
/// Read by `MP3Framer` to cut a byte stream into frames and by `MP3FrameDecoder` to set up
/// the system decoder. Nothing here decodes audio.
struct MP3FrameHeader: Sendable, Hashable {
    enum Version: Sendable, Hashable {
        case mpeg1, mpeg2, mpeg25
    }

    let version: Version
    /// Samples per second of the encoded audio.
    let sampleRate: Int
    /// Bits per second.
    let bitRate: Int
    /// The frame is one byte longer than the bit rate gives (44.1 kHz family streams).
    let hasPadding: Bool
    let channelCount: Int
    /// A 16-bit checksum follows the header.
    let hasChecksum: Bool

    static let byteCount = 4

    /// Nil unless the bytes are the header of a Layer III frame with a table bit rate
    /// ("free format" streams are refused: their frame length cannot be read from a header).
    init?(_ byte0: UInt8, _ byte1: UInt8, _ byte2: UInt8, _ byte3: UInt8) {
        guard byte0 == 0xFF, byte1 & 0xE0 == 0xE0 else { return nil }
        let version: Version
        switch (byte1 >> 3) & 0b11 {
        case 0b11: version = .mpeg1
        case 0b10: version = .mpeg2
        case 0b00: version = .mpeg25
        default: return nil
        }
        // Layer III is 01.
        guard (byte1 >> 1) & 0b11 == 0b01 else { return nil }
        let bitRateIndex = Int(byte2 >> 4)
        let sampleRateIndex = Int((byte2 >> 2) & 0b11)
        guard (1...14).contains(bitRateIndex), sampleRateIndex < 3 else { return nil }

        self.version = version
        hasChecksum = byte1 & 1 == 0
        hasPadding = byte2 & 0b10 != 0
        channelCount = byte3 >> 6 == 0b11 ? 1 : 2
        switch version {
        case .mpeg1:
            bitRate = Self.mpeg1KilobitRates[bitRateIndex - 1] * 1_000
            sampleRate = [44_100, 48_000, 32_000][sampleRateIndex]
        case .mpeg2:
            bitRate = Self.mpeg2KilobitRates[bitRateIndex - 1] * 1_000
            sampleRate = [22_050, 24_000, 16_000][sampleRateIndex]
        case .mpeg25:
            bitRate = Self.mpeg2KilobitRates[bitRateIndex - 1] * 1_000
            sampleRate = [11_025, 12_000, 8_000][sampleRateIndex]
        }
    }

    /// The header at `offset` of `bytes`; nil when fewer than four bytes are there.
    init?(_ bytes: [UInt8], at offset: Int) {
        guard offset >= 0, offset + Self.byteCount <= bytes.count else { return nil }
        self.init(bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3])
    }

    private static let mpeg1KilobitRates = [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
    private static let mpeg2KilobitRates = [8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]

    var samplesPerFrame: Int { version == .mpeg1 ? 1_152 : 576 }

    /// Length of the whole frame, header included.
    var frameByteCount: Int { samplesPerFrame / 8 * bitRate / sampleRate + (hasPadding ? 1 : 0) }

    /// Bytes of side information between the header (and checksum) and the main data.
    var sideInfoByteCount: Int {
        switch (version == .mpeg1, channelCount == 1) {
        case (true, true): 17
        case (true, false): 32
        case (false, true): 9
        case (false, false): 17
        }
    }

    /// Canonical samples one frame decodes to, when that is a whole number.
    var canonicalSamplesPerFrame: Int? {
        let scaled = samplesPerFrame * CanonicalAudio.sampleRate
        return scaled % sampleRate == 0 ? scaled / sampleRate : nil
    }

    /// Both frames can belong to one stream: a decoder set up for one decodes the other.
    /// Bit rate and padding may differ from frame to frame.
    func isSameStream(as other: MP3FrameHeader) -> Bool {
        version == other.version && sampleRate == other.sampleRate && channelCount == other.channelCount
    }

    /// The frames of the stream all have this frame's length: a bit rate and sample rate
    /// that need no padding frames (`MP3StreamFormat` accepts them), and no padding here.
    /// Only then is frame `n` expected `n` frame lengths after the first.
    var hasConstantFrameLength: Bool {
        !hasPadding && MP3StreamFormat(sampleRate: sampleRate, bitRate: bitRate) != nil
    }
}
