import CoreModel
import Foundation

/// One of a book's indexes, read from its INDX records: the table of contents (NCX) of
/// MOBI 6 and KF8 books, and KF8's skeleton, fragment and guide indexes.
///
/// The first INDX record holds the header and the TAGX table, which says how entries encode
/// their tags; the records after it hold the entries (each record's IDXT lists where they
/// start); CNCX records after those hold the strings that entries refer to by offset.
///
/// An entry is a name (a length byte and the bytes), control bytes, then the tag values as
/// forward-encoded integers. For each tag, the bits of its mask in its control byte give how
/// many values it has (times the TAGX's values per entry), or, when they are all set and the
/// mask has more than one bit, a leading integer gives how many bytes of values follow.
/// Those byte counts come first, in tag order, then all the values.
///
/// Sources: the MobileRead wiki's MOBI page (the INDX header fields, the TAGX table, the
/// variable-width integers) and the MIT-licensed documentation of kindling (`src/mobi_dump.rs`,
/// `src/indx.rs`, `src/cncx.rs`: the IDXT, the entry layout, CNCX). Where no prose settles a
/// point (the order of the byte counts), the layout follows what books are found to hold.
struct MOBIIndex: Sendable {
    /// An entry: its name and the values of its tags, in the index's storage.
    struct Entry: Sendable {
        fileprivate let storage: Storage
        fileprivate let number: Int

        var name: ArraySlice<UInt8> {
            let slot = storage.entries[number]
            return storage.names[slot.nameStart..<(slot.nameStart + Int(slot.nameCount))]
        }

        /// The values of `tag`; nil when the entry has none.
        func values(_ tag: Int) -> ArraySlice<Int>? {
            let slot = storage.entries[number]
            for tagSlot in storage.tags[slot.tagStart..<(slot.tagStart + Int(slot.tagCount))] where Int(tagSlot.tag) == tag {
                return storage.values[tagSlot.valueStart..<(tagSlot.valueStart + Int(tagSlot.valueCount))]
            }
            return nil
        }

        func value(_ tag: Int, at position: Int = 0) -> Int? {
            guard let values = values(tag), position >= 0, position < values.count else { return nil }
            return values[values.startIndex + position]
        }

        /// Every tag that has values, with them.
        var tags: [Int: [Int]] {
            let slot = storage.entries[number]
            var tags: [Int: [Int]] = [:]
            for tagSlot in storage.tags[slot.tagStart..<(slot.tagStart + Int(slot.tagCount))] {
                tags[Int(tagSlot.tag)] = Array(storage.values[tagSlot.valueStart..<(tagSlot.valueStart + Int(tagSlot.valueCount))])
            }
            return tags
        }
    }

    /// The entries, in order.
    struct Entries: RandomAccessCollection, Sendable {
        fileprivate let storage: Storage
        var startIndex: Int { 0 }
        var endIndex: Int { storage.entries.count }
        subscript(position: Int) -> Entry { Entry(storage: storage, number: position) }
    }

    static let maxEntries = 500_000
    static let maxRecords = 4096
    static let maxTags = 64
    static let maxValuesPerTag = 4096
    /// The most values one index holds. Far more than a book's table of contents or
    /// fragments have, and it bounds what an index costs however its entries are made.
    static let maxValues = 1 << 21

    private struct TagDefinition {
        var tag: Int
        var valuesPerEntry: Int
        var mask: Int
        var endsControlByte: Bool
    }

    /// Every entry's name and values, flat: an entry costs its name's bytes, a few integers
    /// per tag that has values, and the values, never a collection of its own. A tag with
    /// no values (which costs the file nothing) is not kept.
    fileprivate final class Storage: Sendable {
        struct EntrySlot {
            var nameStart: Int
            var tagStart: Int
            var nameCount: UInt8
            var tagCount: UInt8
        }

        struct TagSlot {
            var valueStart: Int
            var valueCount: UInt16
            var tag: UInt8
        }

        let names: [UInt8]
        let entries: [EntrySlot]
        let tags: [TagSlot]
        let values: [Int]

        init(names: [UInt8], entries: [EntrySlot], tags: [TagSlot], values: [Int]) {
            self.names = names
            self.entries = entries
            self.tags = tags
            self.values = values
        }
    }

    /// What the entries are read into.
    private struct Builder {
        var names: [UInt8] = []
        var entries: [Storage.EntrySlot] = []
        var tags: [Storage.TagSlot] = []
        var values: [Int] = []
        /// The entry being read: what each present tag holds, a count of values or of bytes
        /// of values (kept here so reading an entry allocates nothing).
        var present: [(tag: Int, valueCount: Int?, byteCount: Int?, perEntry: Int)] = []
    }

    let entries: Entries
    private let strings: [[UInt8]]
    private let encoding: MOBITextEncoding

    /// - Parameters:
    ///   - firstRecord: the absolute record number of the index's first INDX record.
    ///   - encoding: the book's, for an index that names none of its own.
    init(database: PalmDatabase, firstRecord: Int, encoding: MOBITextEncoding) throws(BookImportError) {
        guard let header = database.record(firstRecord), header.hasMagic("INDX"),
              let headerLength = header.uint32(at: 4), let recordCount = header.uint32(at: 24),
              let stringRecordCount = header.uint32(at: 52)
        else { throw BookImportError.malformed("no INDX record at \(firstRecord)") }
        self.encoding = header.uint32(at: 28).flatMap(MOBITextEncoding.init(code:)) ?? encoding

        guard header.hasMagic("TAGX", at: headerLength), let tagxLength = header.uint32(at: headerLength + 4),
              let controlByteCount = header.uint32(at: headerLength + 8), (1...16).contains(controlByteCount)
        else { throw BookImportError.malformed("no TAGX table") }
        var definitions: [TagDefinition] = []
        var position = headerLength + 12
        while position + 4 <= headerLength + tagxLength, definitions.count < Self.maxTags,
              let tag = header.byte(at: position), let perEntry = header.byte(at: position + 1),
              let mask = header.byte(at: position + 2), let end = header.byte(at: position + 3) {
            definitions.append(TagDefinition(tag: tag, valuesPerEntry: perEntry, mask: mask, endsControlByte: end & 1 != 0))
            position += 4
        }

        guard recordCount <= Self.maxRecords, stringRecordCount <= Self.maxRecords else {
            throw BookImportError.malformed("index of \(recordCount) records")
        }
        var strings: [[UInt8]] = []
        for offset in 0..<stringRecordCount {
            // A missing string record costs the labels in it, not the index.
            strings.append(database.record(firstRecord + 1 + recordCount + offset) ?? [])
        }
        self.strings = strings

        var builder = Builder()
        for offset in 0..<recordCount {
            guard let record = database.record(firstRecord + 1 + offset) else {
                throw BookImportError.malformed("INDX record missing")
            }
            try Self.readEntries(of: record, definitions: definitions, controlByteCount: controlByteCount, into: &builder)
        }
        entries = Entries(storage: Storage(names: builder.names, entries: builder.entries, tags: builder.tags, values: builder.values))
    }

    /// Opens the index at `record` (relative to `section`), nil when the book has none.
    /// A damaged index is no index: what it would have given (a table of contents) has a
    /// fallback, and the book is still worth reading.
    static func optional(_ record: Int?, in database: PalmDatabase, section: Int, encoding: MOBITextEncoding) -> MOBIIndex? {
        guard let record else { return nil }
        return try? MOBIIndex(database: database, firstRecord: section + record, encoding: encoding)
    }

    /// The string a CNCX offset points at: the record in the high bits, the offset in that
    /// record in the low 16, then a forward-encoded length and the bytes.
    func string(atCNCXOffset offset: Int) -> String? {
        let recordIndex = offset >> 16
        guard strings.indices.contains(recordIndex) else { return nil }
        let record = strings[recordIndex]
        let start = offset & 0xFFFF
        guard let (length, size) = record.forwardVarint(at: start),
              let bytes = record.slice((start + size)..<(start + size + length))
        else { return nil }
        return encoding.string(bytes)
    }

    /// The entry name as text (KF8 fragment names are decimal positions).
    func name(of entry: Entry) -> String {
        encoding.string(entry.name)
    }

    private static func readEntries(
        of record: [UInt8], definitions: [TagDefinition], controlByteCount: Int, into builder: inout Builder
    ) throws(BookImportError) {
        guard record.hasMagic("INDX"), let idxt = record.uint32(at: 20), let count = record.uint32(at: 24),
              record.hasMagic("IDXT", at: idxt)
        else { throw BookImportError.malformed("bad INDX record") }
        // The entry limit, checked before the offsets are read: `count` is the book's claim.
        guard count <= maxEntries - builder.entries.count else { throw BookImportError.malformed("index too long") }
        var starts: [Int] = []
        starts.reserveCapacity(count)
        for index in 0..<count {
            guard let start = record.uint16(at: idxt + 4 + 2 * index) else {
                throw BookImportError.malformed("IDXT cut short")
            }
            starts.append(start)
        }
        for (index, start) in starts.enumerated() {
            guard builder.entries.count < maxEntries else { throw BookImportError.malformed("index too long") }
            let end = min(index + 1 < starts.count ? starts[index + 1] : idxt, record.count)
            guard readEntry(in: record, from: start, to: end, definitions: definitions, controlByteCount: controlByteCount, into: &builder)
            else { throw BookImportError.malformed("bad index entry") }
            guard builder.values.count <= maxValues else { throw BookImportError.malformed("index too large") }
        }
    }

    /// Reads one entry into `builder`; false for an entry that does not hold what its
    /// control bytes say, which makes the whole index unreadable.
    private static func readEntry(
        in record: [UInt8], from start: Int, to end: Int, definitions: [TagDefinition], controlByteCount: Int,
        into builder: inout Builder
    ) -> Bool {
        guard start < end, let nameLength = record.byte(at: start),
              let name = record.slice((start + 1)..<(start + 1 + nameLength)),
              let control = record.slice((start + 1 + nameLength)..<(start + 1 + nameLength + controlByteCount)),
              start + 1 + nameLength + controlByteCount <= end
        else { return false }
        var position = start + 1 + nameLength + controlByteCount

        // What each present tag holds: a count of values, or a count of bytes of values.
        builder.present.removeAll(keepingCapacity: true)
        var controlIndex = control.startIndex
        for definition in definitions {
            if definition.endsControlByte {
                controlIndex += 1
                continue
            }
            guard controlIndex < control.endIndex, definition.mask != 0 else { continue }
            var value = Int(control[controlIndex]) & definition.mask
            guard value != 0 else { continue }
            if value == definition.mask, definition.mask.nonzeroBitCount > 1 {
                guard let (byteCount, size) = record.forwardVarint(at: position, end: end) else { return false }
                position += size
                builder.present.append((definition.tag, nil, byteCount, definition.valuesPerEntry))
            } else {
                value >>= definition.mask.trailingZeroBitCount
                builder.present.append((definition.tag, value, nil, definition.valuesPerEntry))
            }
        }

        let firstTag = builder.tags.count
        for item in builder.present {
            let valueStart = builder.values.count
            if let valueCount = item.valueCount {
                for _ in 0..<min(valueCount * item.perEntry, maxValuesPerTag) {
                    guard let (value, size) = record.forwardVarint(at: position, end: end) else { return false }
                    builder.values.append(value)
                    position += size
                }
            } else if let byteCount = item.byteCount {
                let stop = position + byteCount
                while position < stop, builder.values.count - valueStart < maxValuesPerTag {
                    guard let (value, size) = record.forwardVarint(at: position, end: end) else { return false }
                    builder.values.append(value)
                    position += size
                }
            }
            let valueCount = builder.values.count - valueStart
            // TAGX tags are bytes; only a tag with values is kept.
            if valueCount > 0, let tag = UInt8(exactly: item.tag) {
                builder.tags.append(Storage.TagSlot(valueStart: valueStart, valueCount: UInt16(valueCount), tag: tag))
            }
        }
        builder.entries.append(Storage.EntrySlot(
            nameStart: builder.names.count, tagStart: firstTag, nameCount: UInt8(name.count),
            tagCount: UInt8(builder.tags.count - firstTag)))
        builder.names += name
        return true
    }
}
