import CoreModel
import Foundation

/// Record 0 of a book, or of the KF8 half of a combined file: the PalmDOC header (16 bytes),
/// the MOBI header after it, and the EXTH metadata after that (the MobileRead wiki's MOBI
/// page describes the fields). Offsets below are from the start of the record.
///
/// Record numbers it holds are relative to the record it was read from: a combined file's
/// KF8 header counts from its own record 0.
struct MOBIHeader: Sendable {
    enum Compression: Sendable, Equatable {
        case none
        /// PalmDOC's LZ77 (`PalmDOCCompression`).
        case palmDOC
        /// Huffman codes over a phrase dictionary (`HuffCDICDecoder`).
        case huffCDIC
    }

    static let mobiHeaderOffset = 16
    static let exthFlag = 0x40

    var compression: Compression
    /// Length of the whole text once decompressed, in bytes.
    var textLength: Int
    /// The text is in records 1...textRecordCount.
    var textRecordCount: Int
    var encoding: MOBITextEncoding
    /// 6 and below for MOBI 6 books, 8 for KF8.
    var version: Int
    var fullName: [UInt8]?
    /// A Windows language identifier: the language in the low 10 bits, the region above.
    var locale: Int
    var firstResourceRecord: Int?
    var huffRecord: Int?
    var huffRecordCount: Int
    /// Which trailing entries each text record carries (`TrailingEntries`).
    var extraDataFlags: Int
    /// The table of contents index (INDX records made from the book's NCX).
    var ncxIndex: Int?
    /// KF8: the FDST record, which divides the text into flows.
    var fdstRecord: Int?
    /// KF8: the fragment ("chunk") and skeleton indexes, and the guide's.
    var fragmentIndex: Int?
    var skeletonIndex: Int?
    var guideIndex: Int?
    var exth: EXTHRecords

    var isKF8: Bool { version >= 8 }

    /// Whether a record is a KF8 header: "MOBI" where the MOBI header starts, and a format
    /// version of 8 or more. Checked before the record is read as a header, which would take
    /// any record's bytes 12...13 for its encryption.
    static func isKF8Header(_ record: [UInt8]) -> Bool {
        guard record.hasMagic("MOBI", at: mobiHeaderOffset), let headerLength = record.uint32(at: mobiHeaderOffset + 4),
              mobiHeaderOffset + headerLength >= versionOffset + 4, let version = record.uint32(at: versionOffset)
        else { return false }
        return version >= 8
    }

    /// Where the format version is, from the start of the record.
    private static let versionOffset = 36

    /// - Throws: `.drmProtected` for an encrypted book (checked first, before anything else
    ///   is trusted), `.malformed` for a record that holds no MOBI header or names a
    ///   compression or text encoding there is none of.
    init(record: [UInt8]) throws(BookImportError) {
        guard let compressionCode = record.uint16(at: 0), let textLength = record.uint32(at: 4),
              let recordCount = record.uint16(at: 8), let encryption = record.uint16(at: 12)
        else { throw BookImportError.malformed("record 0 too short") }
        // 1 is the old Mobipocket encryption, 2 the current one; either way the text is
        // unreadable without a key, and none is ever looked for.
        guard encryption == 0 else { throw BookImportError.drmProtected }

        let base = Self.mobiHeaderOffset
        guard record.hasMagic("MOBI", at: base), let headerLength = record.uint32(at: base + 4) else {
            throw BookImportError.malformed("no MOBI header")
        }
        let headerEnd = base + headerLength
        /// A field of the MOBI header, nil when the header is too short to have it.
        func field(_ offset: Int) -> Int? {
            offset + 4 <= headerEnd ? record.uint32(at: offset) : nil
        }
        /// A record number, nil for "none" (all ones) and for record 0, which is this one.
        func recordNumber(_ offset: Int) -> Int? {
            guard let value = field(offset), value != 0xFFFF_FFFF, value != 0 else { return nil }
            return value
        }

        if let drmOffset = field(168), drmOffset != 0xFFFF_FFFF, let drmCount = field(172), drmCount > 0, drmCount != 0xFFFF_FFFF {
            throw BookImportError.drmProtected
        }

        switch compressionCode {
        case 1: compression = .none
        case 2: compression = .palmDOC
        case 17480: compression = .huffCDIC
        default: throw BookImportError.malformed("compression \(compressionCode)")
        }
        let encodingCode = field(28) ?? 1252
        guard let encoding = MOBITextEncoding(code: encodingCode) else {
            throw BookImportError.malformed("text encoding \(encodingCode)")
        }

        self.textLength = textLength
        textRecordCount = recordCount
        self.encoding = encoding
        version = field(Self.versionOffset) ?? 0
        if let offset = field(84), let length = field(88), length > 0,
           let name = record.slice(offset..<(offset + min(length, 4096))) {
            fullName = Array(name)
        }
        locale = field(92) ?? 0
        firstResourceRecord = recordNumber(108)
        huffRecord = recordNumber(112)
        huffRecordCount = field(116) ?? 0
        extraDataFlags = field(240) ?? 0
        ncxIndex = recordNumber(244)
        let isKF8 = version >= 8
        // In MOBI 6 these offsets hold other fields (the first and last content records).
        fdstRecord = isKF8 && (field(196) ?? 0) > 0 ? recordNumber(192) : nil
        fragmentIndex = isKF8 ? recordNumber(248) : nil
        skeletonIndex = isKF8 ? recordNumber(252) : nil
        guideIndex = isKF8 ? recordNumber(260) : nil
        if let flags = field(128), flags & Self.exthFlag != 0 {
            exth = EXTHRecords(record: record, at: headerEnd)
        } else {
            exth = EXTHRecords()
        }
    }
}

/// The EXTH records: metadata as (type, bytes) pairs. Read forgivingly: a damaged entry
/// ends the list, and what came before it is kept.
struct EXTHRecords: Sendable {
    static let maxRecords = 4096

    static let author = 100
    static let isbn = 104
    static let asin = 113
    /// Combined files: the record number of the KF8 half's record 0.
    static let kf8Boundary = 121
    /// KF8: the cover as a `kindle:embed` link.
    static let coverURI = 129
    /// The cover and thumbnail images, as offsets from the first image record.
    static let coverOffset = 201
    static let thumbnailOffset = 202
    static let updatedTitle = 503
    static let language = 524

    private var values: [Int: [[UInt8]]] = [:]

    init() {}

    init(record: [UInt8], at offset: Int) {
        guard record.hasMagic("EXTH", at: offset), let length = record.uint32(at: offset + 4),
              let count = record.uint32(at: offset + 8)
        else { return }
        let end = min(record.count, offset + max(length, 12))
        var position = offset + 12
        for _ in 0..<min(count, Self.maxRecords) {
            guard let type = record.uint32(at: position), let size = record.uint32(at: position + 4),
                  size >= 8, size <= end - position
            else { break }
            values[type, default: []].append(Array(record[(position + 8)..<(position + size)]))
            position += size
        }
    }

    func all(_ type: Int) -> [[UInt8]] {
        values[type] ?? []
    }

    /// A number stored in one to four bytes, big-endian.
    func integer(_ type: Int) -> Int? {
        guard let bytes = values[type]?.first, (1...4).contains(bytes.count) else { return nil }
        return bytes.reduce(0) { $0 << 8 | Int($1) }
    }

    /// Every value of `type` as text: one line each, empty ones left out.
    func strings(_ type: Int, encoding: MOBITextEncoding) -> [String] {
        all(type).map { TextNormalizer.normalizeLine(encoding.string($0)) }.filter { !$0.isEmpty }
    }

    func string(_ type: Int, encoding: MOBITextEncoding) -> String? {
        strings(type, encoding: encoding).first
    }
}
