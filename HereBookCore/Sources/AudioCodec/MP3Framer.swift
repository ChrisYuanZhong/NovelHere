import Foundation

/// Cuts MP3 bytes that arrive in blocks of any size into whole frames.
///
/// Fed by `MP3StreamDecoder`. It finds the first frame (skipping an ID3v2 tag and a
/// Xing/Info/VBRI information frame), then follows the frame lengths in the headers; after
/// bytes that are not a frame it looks for the next pair of consecutive headers. It holds
/// only the bytes that are not yet a whole frame.
struct MP3Framer {
    struct Frame {
        /// Counted from the first audio frame of the stream (or from the index the framer
        /// was started at).
        let index: Int
        /// Where the frame starts in the stream.
        let byteOffset: Int
        let header: MP3FrameHeader
        let bytes: Data

        var endOffset: Int { byteOffset + bytes.count }
    }

    /// Bytes that may precede the first frame without being a tag. More than this is not
    /// an MP3 stream.
    static let maximumLeadingJunk = 16 * 1_024

    /// The header every later frame must agree with; nil until the first frame was found.
    private(set) var streamHeader: MP3FrameHeader?
    /// The stream starts with a Xing or VBRI frame: its frames differ in length.
    private(set) var hasVariableBitRateTag = false

    private var buffer: [UInt8] = []
    /// Index into `buffer` of the first byte not yet given out or skipped.
    private var cursor = 0
    /// Stream offset of `buffer[0]`.
    private var bufferOffset: Int
    private var nextIndex: Int
    /// The previous frame ended exactly at `cursor`.
    private var isInSync = false
    private var leadingJunk = 0
    private var tagBytesToSkip = 0
    private var hasLookedForTag: Bool
    private var hasLookedForInformationFrame: Bool

    /// `byteOffset` is where the bytes that will be appended start in the stream and
    /// `frameIndex` the index of the first frame at or after it. A framer that does not
    /// start at byte 0 is given the stream's header, so that it only accepts its frames.
    init(byteOffset: Int = 0, frameIndex: Int = 0, streamHeader: MP3FrameHeader? = nil) {
        bufferOffset = byteOffset
        nextIndex = frameIndex
        self.streamHeader = streamHeader
        hasLookedForTag = byteOffset != 0
        hasLookedForInformationFrame = byteOffset != 0 || frameIndex != 0
    }

    mutating func append(_ data: Data) {
        if tagBytesToSkip > 0 {
            let skipped = min(tagBytesToSkip, data.count)
            tagBytesToSkip -= skipped
            bufferOffset += skipped
            buffer.append(contentsOf: data.dropFirst(skipped))
        } else {
            buffer.append(contentsOf: data)
        }
    }

    /// The next whole frame, or nil when more bytes are needed. With `atEnd` (no more
    /// bytes will come) a frame that is cut off is dropped and nil means the stream is over.
    mutating func next(atEnd: Bool) throws(MP3DecodeError) -> Frame? {
        guard skipTag(atEnd: atEnd) else { return nil }
        while true {
            compact()
            guard cursor + MP3FrameHeader.byteCount <= buffer.count else { return nil }
            guard let header = MP3FrameHeader(buffer, at: cursor),
                  streamHeader.map(header.isSameStream(as:)) ?? true else {
                try skipByte()
                continue
            }
            let end = cursor + header.frameByteCount
            guard end <= buffer.count else {
                // Cut off, or not a header at all.
                guard atEnd else { return nil }
                try skipByte()
                continue
            }
            if !isInSync {
                // A header alone is too easy to find in other bytes: the next frame must
                // start right behind this one.
                if end + MP3FrameHeader.byteCount > buffer.count, !atEnd { return nil }
                guard let following = MP3FrameHeader(buffer, at: end), following.isSameStream(as: header) else {
                    try skipByte()
                    continue
                }
            }
            let frame = Frame(
                index: nextIndex, byteOffset: bufferOffset + cursor, header: header, bytes: Data(buffer[cursor..<end]))
            cursor = end
            isInSync = true
            streamHeader = streamHeader ?? header
            if !hasLookedForInformationFrame {
                hasLookedForInformationFrame = true
                if isInformationFrame(frame) { continue }
            }
            nextIndex += 1
            return frame
        }
    }

    // MARK: - Bytes that are not audio

    /// False while it is not yet known whether the stream starts with an ID3v2 tag.
    private mutating func skipTag(atEnd: Bool) -> Bool {
        guard !hasLookedForTag else { return true }
        let marker: [UInt8] = [0x49, 0x44, 0x33] // "ID3"
        let tagHeaderLength = 10
        guard buffer.starts(with: marker.prefix(buffer.count)) else {
            hasLookedForTag = true
            return true
        }
        guard buffer.count >= tagHeaderLength else {
            hasLookedForTag = atEnd
            return atEnd
        }
        hasLookedForTag = true
        // Four 7-bit digits; a footer repeats the ten header bytes.
        let size = buffer[6...9].reduce(0) { $0 << 7 | Int($1 & 0x7F) }
        let hasFooter = buffer[5] & 0x10 != 0
        let total = tagHeaderLength + size + (hasFooter ? tagHeaderLength : 0)
        let present = min(total, buffer.count)
        buffer.removeFirst(present)
        bufferOffset += present
        tagBytesToSkip = total - present
        return true
    }

    /// The first frame of some files carries a seek table instead of audio.
    private mutating func isInformationFrame(_ frame: Frame) -> Bool {
        let bytes = [UInt8](frame.bytes)
        func tag(at offset: Int) -> String? {
            guard offset + 4 <= bytes.count else { return nil }
            return String(bytes: bytes[offset..<(offset + 4)], encoding: .ascii)
        }
        let afterSideInfo = MP3FrameHeader.byteCount + (frame.header.hasChecksum ? 2 : 0) + frame.header.sideInfoByteCount
        let fixedOffset = MP3FrameHeader.byteCount + 32
        switch (tag(at: afterSideInfo), tag(at: fixedOffset)) {
        case ("Info", _):
            return true
        case ("Xing", _), (_, "VBRI"):
            hasVariableBitRateTag = true
            return true
        default:
            return false
        }
    }

    private mutating func skipByte() throws(MP3DecodeError) {
        cursor += 1
        isInSync = false
        guard streamHeader == nil else { return }
        leadingJunk += 1
        if leadingJunk > Self.maximumLeadingJunk { throw .notMP3 }
    }

    /// Lets go of the bytes in front of the cursor once they are worth a move.
    private mutating func compact() {
        guard cursor >= 4_096 else { return }
        buffer.removeFirst(cursor)
        bufferOffset += cursor
        cursor = 0
    }
}
