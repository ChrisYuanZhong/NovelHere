import Foundation

/// The entries a book appends to each text record after the compressed text, announced by
/// the MOBI header's extra-data flags (MobileRead wiki, "Trailing entries").
///
/// Every flag above bit 0 stands for one entry that ends in its own size, a backward-encoded
/// variable-width integer counting the whole entry. The entry of the lowest flag is last in
/// the record, so they are removed from the end in the flags' order. Bit 0 stands for the
/// multibyte overlap, innermost: the bytes that complete a character the record boundary
/// cuts (they are at the start of the next record too), counted in the low two bits of the
/// byte after them, which goes with them.
enum TrailingEntries {
    /// How many bytes at the start of `record` are compressed text.
    static func textLength(of record: [UInt8], flags: Int) -> Int {
        var end = record.count
        var entryFlags = (flags & 0xFFFF) >> 1
        while entryFlags != 0, end > 0 {
            if entryFlags & 1 != 0 {
                end -= min(entrySize(endingAt: end, in: record), end)
            }
            entryFlags >>= 1
        }
        if flags & 1 != 0, end > 0 {
            end -= min(Int(record[end - 1] & 0x3) + 1, end)
        }
        return end
    }

    /// The backward-encoded integer that ends at `end`: read from the last byte towards the
    /// front, seven bits per byte, least significant first, until a byte with its high bit
    /// set (the number's first byte).
    static func entrySize(endingAt end: Int, in record: [UInt8]) -> Int {
        var value = 0
        var shift = 0
        var position = end
        while position > 0, shift < 7 * maxVarintBytes {
            position -= 1
            let byte = Int(record[position])
            value |= (byte & 0x7F) << shift
            shift += 7
            if byte & 0x80 != 0 { break }
        }
        return value
    }
}
