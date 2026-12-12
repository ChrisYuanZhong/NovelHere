import Foundation

/// Big-endian reads from a book's bytes that never trap: a read that would go past either
/// end is nil. Every structure of the format is read through these, since every byte of a
/// book is untrusted.
extension Array where Element == UInt8 {
    func byte(at offset: Int) -> Int? {
        guard offset >= 0, offset < count else { return nil }
        return Int(self[offset])
    }

    func uint16(at offset: Int) -> Int? {
        guard offset >= 0, offset <= count - 2 else { return nil }
        return Int(self[offset]) << 8 | Int(self[offset + 1])
    }

    func uint32(at offset: Int) -> Int? {
        guard offset >= 0, offset <= count - 4 else { return nil }
        return Int(self[offset]) << 24 | Int(self[offset + 1]) << 16 | Int(self[offset + 2]) << 8 | Int(self[offset + 3])
    }

    /// The bytes of `range`, or nil when the range is not inside the array.
    func slice(_ range: Range<Int>) -> ArraySlice<UInt8>? {
        guard range.lowerBound >= 0, range.upperBound <= count else { return nil }
        return self[range]
    }

    /// Whether the ASCII `magic` is at `offset`.
    func hasMagic(_ magic: String, at offset: Int = 0) -> Bool {
        let bytes = Array(magic.utf8)
        guard offset >= 0, offset <= count - bytes.count else { return false }
        return self[offset..<(offset + bytes.count)].elementsEqual(bytes)
    }

    /// A forward-encoded variable-width integer (MOBI indexes): seven bits per byte, most
    /// significant first, the last byte marked by its high bit. Nil past the end or for more
    /// than `maxVarintBytes` bytes. `end` bounds the read (the end of the index entry).
    func forwardVarint(at offset: Int, end: Int? = nil) -> (value: Int, length: Int)? {
        let limit = Swift.min(end ?? count, count)
        var value = 0
        var position = offset
        while position >= 0, position < limit, position - offset < maxVarintBytes {
            let byte = Int(self[position])
            value = value << 7 | (byte & 0x7F)
            position += 1
            if byte & 0x80 != 0 { return (value, position - offset) }
        }
        return nil
    }
}

/// Longest variable-width integer read: five bytes hold every 32-bit value.
let maxVarintBytes = 5

extension Data {
    /// The bytes of `range` as an array, or nil when the range is not inside the data.
    func bytes(in range: Range<Int>) -> [UInt8]? {
        guard range.lowerBound >= 0, range.upperBound <= count, range.lowerBound <= range.upperBound else { return nil }
        let base = startIndex
        return [UInt8](self[(base + range.lowerBound)..<(base + range.upperBound)])
    }
}
