import CoreModel
import Foundation

/// The PalmDB container every MOBI and AZW3 book is stored in: a 78-byte header, a list of
/// record offsets, then the records back to back. Record 0 holds the book's headers; the
/// text, the indexes and the images follow in records of their own.
///
/// Offsets are not trusted: a record that starts past the end of the file, or before the
/// record before it, is read as empty rather than refused, so one damaged entry costs at
/// most that record.
public struct PalmDatabase: Sendable {
    static let headerSize = 78
    /// Where the eight bytes of type and creator start in the header (public for the
    /// library's format sniffing, which refuses PalmDOC files by them).
    public static let typeCreatorOffset = 60
    /// Type and creator of a MOBI or KF8 book.
    static let bookTypeCreator = "BOOKMOBI"

    /// The whole file, memory-mapped when the system allows it.
    let data: Data
    /// The database name (up to 31 bytes, NUL-terminated): the title with its spaces
    /// replaced, the last resort for one.
    let name: [UInt8]
    /// Type and creator, eight bytes ("BOOKMOBI" for a book this module reads).
    let typeCreator: [UInt8]
    private let starts: [Int]

    var recordCount: Int { starts.count }

    /// - Throws: `.unsupportedFormat` when the bytes are too short to be a PalmDB at all;
    ///   the caller decides what the type and creator mean.
    init(data: Data) throws(BookImportError) {
        guard let header = data.bytes(in: 0..<Self.headerSize) else {
            throw BookImportError.unsupportedFormat
        }
        self.data = data
        name = Array(header[0..<32].prefix { $0 != 0 })
        typeCreator = Array(header[Self.typeCreatorOffset..<(Self.typeCreatorOffset + 8)])
        let count = header.uint16(at: 76) ?? 0
        let listEnd = Self.headerSize + 8 * count
        guard let list = data.bytes(in: Self.headerSize..<min(listEnd, data.count)), list.count == 8 * count else {
            throw BookImportError.malformed("record list cut short")
        }
        var starts: [Int] = []
        starts.reserveCapacity(count)
        for index in 0..<count {
            // Clamped into the file and kept in order: see the type's comment.
            let offset = list.uint32(at: 8 * index) ?? 0
            starts.append(min(max(offset, listEnd, starts.last ?? 0), data.count))
        }
        self.starts = starts
    }

    /// The byte range of record `index` in the file; nil for no such record.
    func recordRange(_ index: Int) -> Range<Int>? {
        guard starts.indices.contains(index) else { return nil }
        let end = index + 1 < starts.count ? starts[index + 1] : data.count
        return starts[index]..<max(end, starts[index])
    }

    /// A copy of record `index`; nil for no such record.
    func record(_ index: Int) -> [UInt8]? {
        recordRange(index).flatMap { data.bytes(in: $0) }
    }

    /// The first `length` bytes of record `index` (fewer when it is shorter), for telling
    /// what a record holds without copying it.
    func recordPrefix(_ index: Int, length: Int) -> [UInt8]? {
        guard let range = recordRange(index) else { return nil }
        return data.bytes(in: range.lowerBound..<min(range.upperBound, range.lowerBound + length))
    }

    /// The record's bytes as `Data` (an image handed to the app).
    func recordData(_ index: Int) -> Data? {
        guard let range = recordRange(index) else { return nil }
        return data.subdata(in: (data.startIndex + range.lowerBound)..<(data.startIndex + range.upperBound))
    }
}
