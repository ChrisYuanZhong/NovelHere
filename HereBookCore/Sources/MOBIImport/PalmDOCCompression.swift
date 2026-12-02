import CoreModel
import Foundation

/// PalmDOC's LZ77 variant, record by record (MobileRead wiki, "PalmDOC"). Each byte of the
/// input is one of:
///
/// - `0x00`, `0x09...0x7F`: itself;
/// - `0x01...0x08`: that many of the following bytes, copied as they are;
/// - `0x80...0xBF`: with the next byte, a back-reference: 11 bits of distance into what this
///   record has produced so far, 3 bits of length (3...10 bytes);
/// - `0xC0...0xFF`: a space followed by the byte with its high bit cleared.
///
/// A record is compressed on its own, so a back-reference never reaches into the record
/// before it.
enum PalmDOCCompression {
    /// Appends the decompressed record to `output`.
    ///
    /// - Parameter limit: the most bytes this record may add; a record that would produce
    ///   more is cut there (a valid one produces at most the header's record size).
    /// - Throws: `.malformed` for a back-reference to before the record's start.
    static func decompress(_ input: ArraySlice<UInt8>, into output: inout [UInt8], limit: Int) throws(BookImportError) {
        // No byte of input makes more than five of output (a pair copies up to 10), so the
        // record is decoded into a buffer of that size, on raw pointers rather than appends:
        // a book's whole text goes through this loop.
        let capacity = max(0, min(limit, 5 * input.count + 8))
        var outOfRange = false
        let record = [UInt8](unsafeUninitializedCapacity: capacity) { buffer, written in
            written = input.withUnsafeBufferPointer { source in
                decode(source, into: buffer, outOfRange: &outOfRange)
            }
        }
        guard !outOfRange else { throw BookImportError.malformed("PalmDOC back-reference out of range") }
        output.append(contentsOf: record)
    }

    /// Decodes into `buffer`, stopping when it is full; returns how many bytes it wrote.
    private static func decode(
        _ source: UnsafeBufferPointer<UInt8>, into buffer: UnsafeMutableBufferPointer<UInt8>, outOfRange: inout Bool
    ) -> Int {
        let end = buffer.count
        var index = 0
        var count = 0
        while index < source.count, count < end {
            let byte = source[index]
            index += 1
            switch byte {
            case 0x01...0x08:
                let run = min(Int(byte), source.count - index, end - count)
                for offset in 0..<run {
                    buffer[count + offset] = source[index + offset]
                }
                count += run
                index += Int(byte)
            case 0x80...0xBF:
                guard index < source.count else { return count }
                let pair = (Int(byte) << 8 | Int(source[index])) & 0x3FFF
                index += 1
                let distance = pair >> 3
                guard distance > 0, distance <= count else {
                    outOfRange = true
                    return count
                }
                // Byte by byte: a reference may overlap what it produces (a run).
                for _ in 0..<min((pair & 0x7) + 3, end - count) {
                    buffer[count] = buffer[count - distance]
                    count += 1
                }
            case 0xC0...0xFF:
                buffer[count] = 0x20
                count += 1
                if count < end {
                    buffer[count] = byte ^ 0x80
                    count += 1
                }
            default:
                buffer[count] = byte
                count += 1
            }
        }
        return count
    }
}
