import CoreModel
import Foundation

/// The text of one book (a MOBI 6 book, or the KF8 half of a combined file): its text
/// records, each with its trailing entries removed and decompressed, joined and cut at the
/// length the header gives.
enum TextRecords {
    /// The longest text read. Real novels of 30 MB decompress to about 40 MB; past this a
    /// phone could not convert the book anyway.
    static let maxTextBytes = 256 << 20
    /// The most one record may produce. Records hold 4,096 bytes of text; this is far more,
    /// and still keeps a hostile record from claiming the whole budget alone.
    static let maxRecordOutput = 1 << 20
    /// The most records a HUFF/CDIC dictionary may span.
    static let maxHuffRecords = 1024

    /// - Parameter section: the record number of the header's record 0 (0, or the KF8
    ///   half's first record in a combined file).
    static func load(_ database: PalmDatabase, section: Int, header: MOBIHeader) throws(BookImportError) -> [UInt8] {
        guard header.textLength <= maxTextBytes else {
            throw BookImportError.malformed("text of \(header.textLength) bytes")
        }
        var huff: HuffCDICDecoder?
        if header.compression == .huffCDIC {
            guard let first = header.huffRecord, (1...maxHuffRecords).contains(header.huffRecordCount),
                  let huffRecord = database.record(section + first)
            else { throw BookImportError.malformed("no HUFF/CDIC records") }
            var dictionaries: [[UInt8]] = []
            for offset in 1..<header.huffRecordCount {
                guard let record = database.record(section + first + offset) else {
                    throw BookImportError.malformed("CDIC record missing")
                }
                dictionaries.append(record)
            }
            huff = try HuffCDICDecoder(huff: huffRecord, dictionaries: dictionaries)
        }

        var text: [UInt8] = []
        text.reserveCapacity(header.textLength)
        var number = 1
        while number <= header.textRecordCount, text.count < header.textLength {
            guard let record = database.record(section + number) else {
                throw BookImportError.malformed("text record \(number) missing")
            }
            let compressed = record[0..<TrailingEntries.textLength(of: record, flags: header.extraDataFlags)]
            let limit = min(maxRecordOutput, header.textLength - text.count)
            switch header.compression {
            case .none:
                text.append(contentsOf: compressed.prefix(limit))
            case .palmDOC:
                try PalmDOCCompression.decompress(compressed, into: &text, limit: limit)
            case .huffCDIC:
                guard var decoder = huff else { throw BookImportError.malformed("no HUFF/CDIC records") }
                // Out of the optional while it decodes, so its phrase cache is not copied.
                huff = nil
                try decoder.decompress(compressed, into: &text, limit: limit)
                huff = decoder
            }
            number += 1
        }
        return text
    }
}
