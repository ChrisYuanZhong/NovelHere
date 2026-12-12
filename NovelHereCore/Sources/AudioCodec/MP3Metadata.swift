import Foundation

/// The tags an MP3 stream may carry beside its frames, where encoders write them
/// (decision 81: they are part of the format, never stray bytes; the frames stay
/// contiguous):
/// - `leading`, in front of the first audio frame: an ID3v2 tag ("ID3"; its size is four
///   7-bit digits, a footer adds ten bytes);
/// - `trailing`, behind the last audio frame, followed by nothing but such tags: an APE tag
///   ("APETAGEX": a 32-byte header, whose size counts its items and its footer) and an
///   ID3v1 tag ("TAG", 128 bytes).
///
/// Used by `MP3Framer`, only where a frame header is expected. A frame header starts with
/// 0xFF, which none of the three markers does, so a tag is never taken for audio or audio
/// for a tag. Anything else between frames, a tag included, is stray bytes.
enum MP3Metadata {
    enum Place {
        /// In front of the first audio frame: an ID3v2 tag.
        case leading
        /// Behind the last audio frame: an APE or an ID3v1 tag.
        case trailing
    }

    enum Scan: Equatable {
        /// A tag of this many bytes starts here.
        case tag(byteCount: Int)
        /// The bytes so far start like a tag; more are needed to tell.
        case needsMoreBytes
        /// No tag starts here.
        case none
    }

    static let apeTagLength = 32
    private static let id3v2HeaderLength = 10
    private static let id3v1Length = 128
    private static let id3v2Marker: [UInt8] = Array("ID3".utf8)
    private static let id3v1Marker: [UInt8] = Array("TAG".utf8)
    private static let apeMarker: [UInt8] = Array("APETAGEX".utf8)

    /// The tag of `place` that starts at `offset` of `bytes`. With `atEnd`, no more bytes
    /// will come.
    static func scan(_ bytes: [UInt8], at offset: Int, atEnd: Bool, place: Place) -> Scan {
        let available = bytes.count - offset
        func startsWith(_ marker: [UInt8]) -> Bool {
            let length = min(marker.count, available)
            return length > 0 && bytes[offset..<(offset + length)].elementsEqual(marker.prefix(length))
        }
        func needs(_ count: Int) -> Scan? {
            available >= count ? nil : (atEnd ? Scan.none : .needsMoreBytes)
        }

        if place == .leading {
            guard startsWith(id3v2Marker) else { return .none }
            if let short = needs(id3v2HeaderLength) { return short }
            let header = bytes[offset..<(offset + id3v2HeaderLength)].map { $0 }
            // A version and a revision below 0xFF, and four 7-bit size digits.
            guard header[3] != 0xFF, header[4] != 0xFF, header[6...9].allSatisfy({ $0 < 0x80 }) else { return .none }
            let size = header[6...9].reduce(0) { $0 << 7 | Int($1) }
            let hasFooter = header[5] & 0x10 != 0
            return .tag(byteCount: id3v2HeaderLength + size + (hasFooter ? id3v2HeaderLength : 0))
        }
        if startsWith(apeMarker) {
            if let short = needs(apeTagLength) { return short }
            guard let ape = APETag(bytes, at: offset) else { return .none }
            if ape.isHeader { return .tag(byteCount: apeTagLength + ape.size) }
            // A footer where a frame header is expected: a tag with no items.
            return ape.size == apeTagLength ? .tag(byteCount: apeTagLength) : .none
        }
        if startsWith(id3v1Marker) {
            if let short = needs(id3v1Length) { return short }
            return .tag(byteCount: id3v1Length)
        }
        return .none
    }

    /// An APE tag's footer at `offset` whose items are exactly the `precedingBytes` before
    /// it: a tag written without a header, whose items could not be told from stray bytes
    /// until its footer came. `.tag` with the footer's 32 bytes.
    static func apeFooter(_ bytes: [UInt8], at offset: Int, precedingBytes: Int, atEnd: Bool) -> Scan {
        let available = bytes.count - offset
        let length = min(apeMarker.count, available)
        guard precedingBytes > 0, length > 0, bytes[offset..<(offset + length)].elementsEqual(apeMarker.prefix(length)) else {
            return .none
        }
        guard available >= apeTagLength else { return atEnd ? .none : .needsMoreBytes }
        guard let ape = APETag(bytes, at: offset), !ape.isHeader, ape.size == precedingBytes + apeTagLength else {
            return .none
        }
        return .tag(byteCount: apeTagLength)
    }

    /// The 32 bytes that open or close an APE tag: "APETAGEX", a version, the size of the
    /// items and the footer, an item count, flags (bit 29: this is the header), eight zeros.
    private struct APETag {
        let size: Int
        let isHeader: Bool

        init?(_ bytes: [UInt8], at offset: Int) {
            func word(_ at: Int) -> Int {
                (0..<4).reduce(0) { $0 | Int(bytes[offset + at + $1]) << (8 * $1) }
            }
            let version = word(8)
            guard version == 1_000 || version == 2_000, word(12) >= MP3Metadata.apeTagLength else { return nil }
            size = word(12)
            isHeader = word(20) & (1 << 29) != 0
        }
    }
}
