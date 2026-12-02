import Foundation

// A small writer of PalmDB books for the tests, from the same public format descriptions
// the reader follows. It writes only what the reader reads, and nothing from any book.

/// Big-endian appends.
extension Array where Element == UInt8 {
    mutating func appendUInt16(_ value: Int) {
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8(value & 0xFF))
    }

    mutating func appendUInt32(_ value: Int) {
        appendUInt16((value >> 16) & 0xFFFF)
        appendUInt16(value & 0xFFFF)
    }

    mutating func setUInt32(_ value: Int, at offset: Int) {
        self[offset] = UInt8((value >> 24) & 0xFF)
        self[offset + 1] = UInt8((value >> 16) & 0xFF)
        self[offset + 2] = UInt8((value >> 8) & 0xFF)
        self[offset + 3] = UInt8(value & 0xFF)
    }

    mutating func setUInt16(_ value: Int, at offset: Int) {
        self[offset] = UInt8((value >> 8) & 0xFF)
        self[offset + 1] = UInt8(value & 0xFF)
    }

    mutating func pad(to multiple: Int) {
        while count % multiple != 0 { append(0) }
    }
}

/// A forward-encoded variable-width integer: seven bits per byte, most significant first,
/// the last byte marked.
func forwardVarint(_ value: Int) -> [UInt8] {
    var groups: [UInt8] = [UInt8(value & 0x7F) | 0x80]
    var rest = value >> 7
    while rest > 0 {
        groups.insert(UInt8(rest & 0x7F), at: 0)
        rest >>= 7
    }
    return groups
}

/// A backward-encoded one: the first byte marked, read from the end.
func backwardVarint(_ value: Int) -> [UInt8] {
    var groups: [UInt8] = [UInt8(value & 0x7F)]
    var rest = value >> 7
    while rest > 0 {
        groups.insert(UInt8(rest & 0x7F), at: 0)
        rest >>= 7
    }
    groups[0] |= 0x80
    return groups
}

/// The container: a header, the record list, the records.
struct PalmDBWriter {
    var name = "Test_Book"
    var typeCreator = "BOOKMOBI"
    var records: [[UInt8]] = []

    func data() -> Data {
        var bytes: [UInt8] = Array(name.utf8.prefix(31))
        while bytes.count < 32 { bytes.append(0) }
        bytes.appendUInt16(0)            // attributes
        bytes.appendUInt16(0)            // version
        for _ in 0..<6 { bytes.appendUInt32(0) }   // dates, modification number, app info, sort info
        bytes += Array(typeCreator.utf8.prefix(8))
        while bytes.count < 68 { bytes.append(0x20) }
        bytes.appendUInt32(0)            // unique ID seed
        bytes.appendUInt32(0)            // next record list
        bytes.appendUInt16(records.count)
        var offset = bytes.count + 8 * records.count + 2
        for (index, record) in records.enumerated() {
            bytes.appendUInt32(offset)
            bytes.appendUInt32(2 * index)   // attributes and unique ID
            offset += record.count
        }
        bytes.appendUInt16(0)            // the gap the format leaves
        for record in records { bytes += record }
        return Data(bytes)
    }
}

/// PalmDOC compression, greedily, in a short window: enough for the tests' small texts.
enum PalmDOCEncoder {
    static func compress(_ input: [UInt8]) -> [UInt8] {
        var output: [UInt8] = []
        var literals: [UInt8] = []
        func flushLiterals() {
            var index = 0
            while index < literals.count {
                let count = min(8, literals.count - index)
                output.append(UInt8(count))
                output += literals[index..<(index + count)]
                index += count
            }
            literals.removeAll()
        }
        var position = 0
        while position < input.count {
            // The longest earlier match of 3...10 bytes within 512 bytes.
            var bestLength = 0
            var bestDistance = 0
            var candidate = max(0, position - 512)
            while candidate < position {
                var length = 0
                while length < 10, position + length < input.count, input[candidate + length] == input[position + length] {
                    length += 1
                }
                if length >= 3, length > bestLength {
                    bestLength = length
                    bestDistance = position - candidate
                }
                candidate += 1
            }
            if bestLength >= 3 {
                flushLiterals()
                let pair = 0x8000 | bestDistance << 3 | (bestLength - 3)
                output.append(UInt8(pair >> 8))
                output.append(UInt8(pair & 0xFF))
                position += bestLength
                continue
            }
            let byte = input[position]
            if byte == 0x20, position + 1 < input.count, (0x40...0x7F).contains(input[position + 1]) {
                flushLiterals()
                output.append(input[position + 1] ^ 0x80)
                position += 2
            } else if byte == 0 || (0x09...0x7F).contains(byte) {
                flushLiterals()
                output.append(byte)
                position += 1
            } else {
                literals.append(byte)
                position += 1
            }
        }
        flushLiterals()
        return output
    }
}

/// How the text records of a fixture are written.
struct TextRecordOptions {
    enum Compression { case none, palmDOC, huffCDIC }

    var compression: Compression = .palmDOC
    var recordSize = 4096
    /// Bit 0: the multibyte overlap; bit 1 (and up): a trailing entry of junk.
    var extraDataFlags = 0x3
}

/// Cuts a text into records and writes each with its trailing entries.
enum TextRecordWriter {
    /// The records, and with HUFF/CDIC compression the HUFF and CDIC records.
    static func records(
        for text: [UInt8], options: TextRecordOptions
    ) -> (text: [[UInt8]], huff: [[UInt8]]) {
        var huffEncoder: HuffCDICEncoder?
        var huffRecords: [[UInt8]] = []
        if options.compression == .huffCDIC {
            let encoder = HuffCDICEncoder(training: text)
            huffRecords = encoder.records()
            huffEncoder = encoder
        }
        var records: [[UInt8]] = []
        var start = 0
        while start < text.count {
            let end = min(start + options.recordSize, text.count)
            let chunk = Array(text[start..<end])
            var record: [UInt8]
            switch options.compression {
            case .none: record = chunk
            case .palmDOC: record = PalmDOCEncoder.compress(chunk)
            case .huffCDIC: record = huffEncoder?.encode(chunk) ?? chunk
            }
            if options.extraDataFlags & 1 != 0 {
                // The bytes that finish a UTF-8 character the cut splits.
                var overlap: [UInt8] = []
                var index = end
                while index < text.count, text[index] & 0xC0 == 0x80, overlap.count < 3 {
                    overlap.append(text[index])
                    index += 1
                }
                record += overlap
                record.append(UInt8(overlap.count))
            }
            var flags = options.extraDataFlags >> 1
            var bit = 1
            var entries: [[UInt8]] = []
            while flags != 0 {
                if flags & 1 != 0 {
                    // Junk of a few bytes, then its size counting itself.
                    let junk: [UInt8] = Array(repeating: UInt8(0xA0 + bit), count: bit + 1)
                    let size = junk.count + 1
                    entries.append(junk + backwardVarint(size))
                }
                flags >>= 1
                bit += 1
            }
            // The lowest flag's entry goes last.
            for entry in entries.reversed() { record += entry }
            records.append(record)
            start = end
        }
        return (records, huffRecords)
    }
}
