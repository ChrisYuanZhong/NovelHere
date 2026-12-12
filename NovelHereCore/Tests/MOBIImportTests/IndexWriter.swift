import Foundation

/// Writes a MOBI index for the tests: the primary INDX record with its TAGX table, one INDX
/// record of entries (or more, `entriesPerRecord` at a time), then the CNCX records of its
/// strings.
struct IndexWriter {
    struct Tag {
        var tag: Int
        var valuesPerEntry: Int
        var mask: Int
        /// Marks the end of a control byte (the other fields are 0).
        var endsControlByte = false

        static let endOfControlByte = Tag(tag: 0, valuesPerEntry: 0, mask: 0, endsControlByte: true)
    }

    struct Entry {
        var name: [UInt8]
        var values: [Int: [Int]]
    }

    var tags: [Tag]
    var entries: [Entry] = []
    var entriesPerRecord = 1000
    /// Strings entries point at by CNCX offset (`cncxOffset(of:)`).
    private(set) var strings: [[UInt8]] = []
    private var stringOffsets: [Int] = []

    static let ncxTags = [
        Tag(tag: 1, valuesPerEntry: 1, mask: 1), Tag(tag: 2, valuesPerEntry: 1, mask: 2),
        Tag(tag: 3, valuesPerEntry: 1, mask: 4), Tag(tag: 4, valuesPerEntry: 1, mask: 8),
        Tag(tag: 21, valuesPerEntry: 1, mask: 16), Tag(tag: 22, valuesPerEntry: 1, mask: 32),
        Tag(tag: 23, valuesPerEntry: 1, mask: 64), Tag(tag: 6, valuesPerEntry: 2, mask: 128), .endOfControlByte,
    ]
    static let skeletonTags = [
        Tag(tag: 1, valuesPerEntry: 1, mask: 3), Tag(tag: 6, valuesPerEntry: 2, mask: 12), .endOfControlByte,
    ]
    static let fragmentTags = [
        Tag(tag: 2, valuesPerEntry: 1, mask: 1), Tag(tag: 3, valuesPerEntry: 1, mask: 2),
        Tag(tag: 4, valuesPerEntry: 1, mask: 4), Tag(tag: 6, valuesPerEntry: 2, mask: 8), .endOfControlByte,
    ]
    static let guideTags = [
        Tag(tag: 1, valuesPerEntry: 1, mask: 1), Tag(tag: 6, valuesPerEntry: 2, mask: 2), .endOfControlByte,
    ]

    init(tags: [Tag]) {
        self.tags = tags
    }

    /// Adds a string to the CNCX records and returns its offset (record in the high bits).
    mutating func cncxOffset(of string: String) -> Int {
        let bytes = forwardVarint(string.utf8.count) + Array(string.utf8)
        if strings.isEmpty || strings[strings.count - 1].count + bytes.count > 0xFFF0 {
            strings.append([])
        }
        let offset = (strings.count - 1) << 16 | strings[strings.count - 1].count
        strings[strings.count - 1] += bytes
        return offset
    }

    mutating func add(name: String, _ values: [Int: [Int]]) {
        entries.append(Entry(name: Array(name.utf8), values: values))
    }

    func records() -> [[UInt8]] {
        var dataRecords: [[UInt8]] = []
        var start = 0
        repeat {
            let slice = Array(entries[start..<min(start + entriesPerRecord, entries.count)])
            dataRecords.append(dataRecord(slice))
            start += entriesPerRecord
        } while start < entries.count

        var primary: [UInt8] = Array("INDX".utf8)
        primary.appendUInt32(192)             // header length
        primary.appendUInt32(0)               // index type
        primary.appendUInt32(0)
        primary.appendUInt32(2)
        primary.appendUInt32(0)               // IDXT (none in the primary record here)
        primary.appendUInt32(dataRecords.count)
        primary.appendUInt32(65001)           // encoding
        primary.appendUInt32(0xFFFF_FFFF)     // language
        primary.appendUInt32(entries.count)   // all entries
        primary.appendUInt32(0)
        primary.appendUInt32(0)
        primary.appendUInt32(0)
        primary.appendUInt32(strings.count)   // CNCX records
        while primary.count < 192 { primary.append(0) }
        primary += Array("TAGX".utf8)
        primary.appendUInt32(12 + 4 * tags.count)
        primary.appendUInt32(tags.filter(\.endsControlByte).count)
        for tag in tags {
            primary += [UInt8(tag.tag), UInt8(tag.valuesPerEntry), UInt8(tag.mask), tag.endsControlByte ? 1 : 0]
        }
        return [primary] + dataRecords + strings
    }

    private func dataRecord(_ entries: [Entry]) -> [UInt8] {
        var record: [UInt8] = Array("INDX".utf8)
        record.appendUInt32(192)
        while record.count < 192 { record.append(0) }
        var starts: [Int] = []
        for entry in entries {
            starts.append(record.count)
            record += encode(entry)
        }
        record.pad(to: 4)
        let idxt = record.count
        record += Array("IDXT".utf8)
        for start in starts { record.appendUInt16(start) }
        record.pad(to: 4)
        record.setUInt32(idxt, at: 20)
        record.setUInt32(entries.count, at: 24)
        return record
    }

    private func encode(_ entry: Entry) -> [UInt8] {
        var control = [UInt8](repeating: 0, count: tags.filter(\.endsControlByte).count)
        var byteCounts: [UInt8] = []
        var values: [UInt8] = []
        var controlIndex = 0
        for tag in tags {
            if tag.endsControlByte {
                controlIndex += 1
                continue
            }
            guard let tagValues = entry.values[tag.tag], !tagValues.isEmpty else { continue }
            let count = tagValues.count / tag.valuesPerEntry
            let shift = tag.mask.trailingZeroBitCount
            var encoded: [UInt8] = []
            for value in tagValues { encoded += forwardVarint(value) }
            if tag.mask.nonzeroBitCount == 1 {
                // One bit: present, with one set of values.
                control[controlIndex] |= UInt8(tag.mask)
            } else if count << shift < tag.mask {
                control[controlIndex] |= UInt8(count << shift)
            } else {
                // Too many to count in the control bits: all of them set, and a byte count.
                control[controlIndex] |= UInt8(tag.mask)
                byteCounts += forwardVarint(encoded.count)
            }
            values += encoded
        }
        return [UInt8(entry.name.count)] + entry.name + control + byteCounts + values
    }
}
