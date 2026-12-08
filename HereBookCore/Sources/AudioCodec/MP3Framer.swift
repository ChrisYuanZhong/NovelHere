import Foundation

/// Cuts MP3 bytes that arrive in blocks of any size into whole frames.
///
/// Fed by `MP3StreamDecoder`. It finds the first frame (skipping a Xing/Info/VBRI
/// information frame), then follows the frame lengths in the headers; after bytes that are
/// not a frame it looks for the next pair of consecutive headers. The format's tags
/// (`MP3Metadata`) are passed over by their declared length where encoders write them: an
/// ID3v2 tag in front of the first audio frame, APE and ID3v1 tags behind the last one.
/// Behind a trailing tag nothing but such tags may follow: a frame there is stray bytes,
/// as is anything else between frames, so the frames of valid audio are contiguous. It
/// holds only the bytes that are not yet a whole frame.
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
    /// Bytes passed over because they are not part of a frame or a tag: before the first
    /// frame, between frames, and a frame cut off at the end. Bytes still held
    /// (`heldByteCount`) are not counted yet.
    private(set) var skippedByteCount = 0

    private var buffer: [UInt8] = []
    /// Index into `buffer` of the first byte not yet given out or skipped.
    private var cursor = 0
    /// Stream offset of `buffer[0]`.
    private var bufferOffset: Int
    private var nextIndex: Int
    /// The previous frame ended exactly at `cursor`.
    private var isInSync = false
    /// A frame header is expected at `cursor`: the start, or right behind a frame or a
    /// tag. Only there is a tag looked for.
    private var isAtBoundary = true
    /// A trailing tag was passed over: no audio frame may follow.
    private var isInTrailer = false
    /// Bytes skipped since the last boundary: the items of an APE tag without a header,
    /// once its footer shows them for what they are.
    private var skippedSinceBoundary = 0
    private var leadingJunk = 0
    /// Bytes of a tag that have not arrived yet: dropped as they come.
    private var tagBytesToSkip = 0
    /// Bytes of that tag passed over so far: stray after all if the stream ends before
    /// the tag does.
    private var unfinishedTagBytes = 0
    private var hasLookedForInformationFrame: Bool

    /// `byteOffset` is where the bytes that will be appended start in the stream and
    /// `frameIndex` the index of the first frame at or after it. A framer that does not
    /// start at byte 0 is given the stream's header, so that it only accepts its frames.
    init(byteOffset: Int = 0, frameIndex: Int = 0, streamHeader: MP3FrameHeader? = nil) {
        bufferOffset = byteOffset
        nextIndex = frameIndex
        self.streamHeader = streamHeader
        hasLookedForInformationFrame = byteOffset != 0 || frameIndex != 0
    }

    mutating func append(_ data: Data) {
        if tagBytesToSkip > 0 {
            let skipped = min(tagBytesToSkip, data.count)
            tagBytesToSkip -= skipped
            unfinishedTagBytes = tagBytesToSkip > 0 ? unfinishedTagBytes + skipped : 0
            bufferOffset += skipped
            buffer.append(contentsOf: data.dropFirst(skipped))
        } else {
            buffer.append(contentsOf: data)
        }
    }

    /// The next whole frame, or nil when more bytes are needed. With `atEnd` (no more
    /// bytes will come) a frame that is cut off is dropped and nil means the stream is over.
    mutating func next(atEnd: Bool) throws(MP3DecodeError) -> Frame? {
        while true {
            compact()
            guard tagBytesToSkip == 0 else { return nil }
            // Before the first audio frame a leading tag, behind one a trailing tag.
            let place: MP3Metadata.Place = streamHeader == nil ? .leading : .trailing
            if isAtBoundary {
                switch MP3Metadata.scan(buffer, at: cursor, atEnd: atEnd, place: place) {
                case .tag(let byteCount):
                    passOver(tag: byteCount, place: place)
                    continue
                case .needsMoreBytes:
                    return nil
                case .none:
                    break
                }
            } else if place == .trailing {
                switch MP3Metadata.apeFooter(buffer, at: cursor, precedingBytes: skippedSinceBoundary, atEnd: atEnd) {
                case .tag(let byteCount):
                    // The bytes skipped since the boundary were the tag's items.
                    skippedByteCount -= skippedSinceBoundary
                    passOver(tag: byteCount, place: place)
                    continue
                case .needsMoreBytes:
                    return nil
                case .none:
                    break
                }
            }
            if isInTrailer {
                // Behind a trailing tag only tags: a frame here is not audio of the stream.
                guard cursor < buffer.count else { return nil }
                try skipByte()
                continue
            }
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
                // A header alone is too easy to find in other bytes: the next frame, or a
                // trailing tag, must start right behind this one. At the end of the stream
                // there may be no room for either: a last frame (a stream of one frame,
                // decision 81's shortest answer) stands on its own.
                if end + MP3FrameHeader.byteCount > buffer.count {
                    guard atEnd else { return nil }
                } else if MP3FrameHeader(buffer, at: end).map({ $0.isSameStream(as: header) }) != true {
                    switch MP3Metadata.scan(buffer, at: end, atEnd: atEnd, place: .trailing) {
                    case .tag:
                        break
                    case .needsMoreBytes:
                        return nil
                    case .none:
                        try skipByte()
                        continue
                    }
                }
            }
            let frame = Frame(
                index: nextIndex, byteOffset: bufferOffset + cursor, header: header, bytes: Data(buffer[cursor..<end]))
            cursor = end
            isInSync = true
            isAtBoundary = true
            skippedSinceBoundary = 0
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

    /// Passes over a tag of `byteCount` bytes at the cursor, those that have not arrived
    /// yet included. Behind a leading tag a frame header is expected (the first frame may
    /// be an information frame); behind a trailing tag only another trailing tag.
    private mutating func passOver(tag byteCount: Int, place: MP3Metadata.Place) {
        let present = min(byteCount, buffer.count - cursor)
        cursor += present
        if byteCount > present {
            bufferOffset += cursor
            buffer.removeAll(keepingCapacity: true)
            cursor = 0
            tagBytesToSkip = byteCount - present
            unfinishedTagBytes = present
        }
        isAtBoundary = true
        skippedSinceBoundary = 0
        if place == .trailing { isInTrailer = true }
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
        skippedByteCount += 1
        skippedSinceBoundary += 1
        isInSync = false
        isAtBoundary = false
        guard streamHeader == nil else { return }
        leadingJunk += 1
        if leadingJunk > Self.maximumLeadingJunk { throw .notMP3 }
    }

    /// Bytes appended that are neither given out in a frame nor passed over: after the last
    /// `next(atEnd: true)`, the end of the stream that is too short to hold a frame header,
    /// or a tag that the stream ends inside of.
    var heldByteCount: Int { buffer.count - cursor + (tagBytesToSkip > 0 ? unfinishedTagBytes : 0) }

    /// Lets go of the bytes in front of the cursor once they are worth a move: at least 4 kB
    /// and at least half the buffer, so each byte is moved a bounded number of times also
    /// when a whole body was appended at once.
    private mutating func compact() {
        guard cursor >= 4_096, cursor >= buffer.count / 2 else { return }
        buffer.removeFirst(cursor)
        bufferOffset += cursor
        cursor = 0
    }
}
