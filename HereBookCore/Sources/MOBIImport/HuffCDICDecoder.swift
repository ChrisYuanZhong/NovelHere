import CoreModel
import Foundation

/// Mobipocket's HUFF/CDIC compression (type 17480): each text record is a stream of Huffman
/// codes, each code the index of a phrase in a dictionary, and a phrase may itself be such a
/// stream. No original specification was ever published; this follows the MIT-licensed
/// descriptions in xo/magic (`compress/huffcdic`, its documentation) and kindling
/// (`src/huffcdic.rs`, its module documentation), with the record numbers from the
/// MobileRead wiki's MOBI page (header offsets 112 and 116). Both projects are credited in
/// the app's Acknowledgments. The records:
///
/// - The HUFF record: "HUFF", its header length, the offset of a 256-entry table indexed by
///   the next 8 bits of the stream, and the offset of a 64-entry table of the lowest and
///   highest code of each length 1...32 (big-endian; little-endian copies follow and are
///   not used). A 256-table entry holds the code length in bits 0...4, a flag in bit 7 that
///   the length is final (the code is at most 8 bits), and the highest code of that length
///   in bits 8...31.
/// - Codes are canonical, numbered down from each length's highest code: the phrase index is
///   that code minus the code read. Longer codes sort below shorter ones, so a code whose
///   length the 256-table leaves open is as long as the first length whose lowest code it
///   reaches.
/// - The CDIC records (those after the HUFF record): "CDIC", header length, the number of
///   phrases in the book, and the bits of a phrase index one record covers (it holds up to
///   2^bits phrases). Then a big-endian 16-bit offset per phrase, from the end of the
///   header, to the phrase: a 16-bit length whose high bit marks a phrase that is stored
///   as it is (otherwise it is compressed in turn), and the phrase's bytes.
///
/// Phrases are read where they are in the CDIC records, never copied: nothing stops a
/// dictionary from pointing many phrases at the same bytes. A compressed phrase is expanded
/// the first time it is used and kept. Expansion is bounded in depth, in length and in total,
/// and so is the work: each compressed phrase is expanded once, and their lengths together
/// may come to twice the dictionary's size (phrases that are the dictionary's own bytes come
/// to less than its size), so a hostile dictionary cannot recurse, grow or run without end.
struct HuffCDICDecoder {
    static let maxPhrases = 1 << 21
    static let maxDepth = 32
    /// The most bytes one phrase may expand to.
    static let maxPhraseLength = 1 << 16
    /// The most bytes all expanded phrases together may hold.
    static let maxExpandedBytes = 128 << 20

    private struct TableEntry {
        var codeLength: Int
        var isFinal: Bool
        /// The highest code of that length, left-justified in 32 bits with the low bits set.
        var maxCode: UInt64
    }

    private enum PhraseState: UInt8 {
        case stored
        case compressed
        case expanding
        /// Its expansion is `expansions[start]`.
        case expanded
    }

    /// Where a phrase's bytes are: `dictionaries[dictionary][start..<(start + length)]`.
    private struct Phrase {
        var start: Int
        var length: UInt16
        var dictionary: UInt16
        var state: PhraseState
    }

    private let table: [TableEntry]
    /// Indexed by code length (0 unused): the lowest code, left-justified in 32 bits.
    private let minCodes: [UInt64]
    /// Indexed by code length: the highest code, left-justified with the low bits set.
    private let maxCodes: [UInt64]
    private let dictionaries: [[UInt8]]
    private var phrases: [Phrase]
    private var expansions: [[UInt8]] = []
    private var expandedBytes = 0
    /// Bytes of compressed phrases that may still be expanded.
    private var expansionBudget: Int

    /// - Parameters:
    ///   - huff: the HUFF record.
    ///   - dictionaries: the CDIC records, in order.
    init(huff: [UInt8], dictionaries: [[UInt8]]) throws(BookImportError) {
        guard huff.hasMagic("HUFF"), let tableOffset = huff.uint32(at: 8), let baseOffset = huff.uint32(at: 12) else {
            throw BookImportError.malformed("no HUFF record")
        }
        var table: [TableEntry] = []
        table.reserveCapacity(256)
        for index in 0..<256 {
            guard let value = huff.uint32(at: tableOffset + 4 * index) else {
                throw BookImportError.malformed("HUFF table cut short")
            }
            let length = value & 0x1F
            guard length > 0 else { throw BookImportError.malformed("HUFF code length 0") }
            let isFinal = value & 0x80 != 0
            let maxCode = ((UInt64(value >> 8) + 1) << UInt64(32 - length)) &- 1
            table.append(TableEntry(codeLength: length, isFinal: isFinal, maxCode: maxCode))
        }
        var minCodes = [UInt64](repeating: 0, count: 33)
        var maxCodes = [UInt64](repeating: 0, count: 33)
        for length in 1...32 {
            guard let low = huff.uint32(at: baseOffset + 8 * (length - 1)),
                  let high = huff.uint32(at: baseOffset + 8 * (length - 1) + 4)
            else { throw BookImportError.malformed("HUFF base table cut short") }
            minCodes[length] = UInt64(low) << UInt64(32 - length)
            maxCodes[length] = ((UInt64(high) + 1) << UInt64(32 - length)) &- 1
        }

        guard dictionaries.count <= Int(UInt16.max) else { throw BookImportError.malformed("too many CDIC records") }
        var phrases: [Phrase] = []
        for (number, dictionary) in dictionaries.enumerated() {
            guard dictionary.hasMagic("CDIC"), let headerLength = dictionary.uint32(at: 4),
                  let total = dictionary.uint32(at: 8), let bits = dictionary.uint32(at: 12), bits <= 16
            else { throw BookImportError.malformed("bad CDIC record") }
            let count = min(1 << bits, max(min(total, Self.maxPhrases) - phrases.count, 0))
            for index in 0..<count {
                guard let offset = dictionary.uint16(at: headerLength + 2 * index),
                      let header = dictionary.uint16(at: headerLength + offset)
                else { throw BookImportError.malformed("CDIC phrase offset out of range") }
                let start = headerLength + offset + 2
                let length = header & 0x7FFF
                guard start + length <= dictionary.count else {
                    throw BookImportError.malformed("CDIC phrase out of range")
                }
                phrases.append(Phrase(
                    start: start, length: UInt16(length), dictionary: UInt16(number),
                    state: header & 0x8000 != 0 ? .stored : .compressed))
            }
        }
        self.table = table
        self.minCodes = minCodes
        self.maxCodes = maxCodes
        self.dictionaries = dictionaries
        self.phrases = phrases
        expansionBudget = 2 * dictionaries.reduce(0) { $0 + $1.count }
    }

    /// Appends the decompressed record to `output`, at most `limit` bytes of it.
    mutating func decompress(_ input: ArraySlice<UInt8>, into output: inout [UInt8], limit: Int) throws(BookImportError) {
        try decode(input, into: &output, limit: limit, depth: 0)
    }

    private mutating func decode(_ input: ArraySlice<UInt8>, into output: inout [UInt8], limit: Int, depth: Int) throws(BookImportError) {
        let end = output.count + limit
        let bitCount = input.count * 8
        var position = 0
        while output.count < end {
            let code = Self.peek32(input, bit: position)
            let entry = table[Int(code >> 24)]
            var length = entry.codeLength
            var maxCode = entry.maxCode
            if !entry.isFinal {
                while length <= 32, code < minCodes[length] { length += 1 }
                guard length <= 32 else {
                    // What is left after the last code, padded with zeros, need not be one.
                    if bitCount - position < 32 { return }
                    throw BookImportError.malformed("HUFF code too long")
                }
                maxCode = maxCodes[length]
            }
            // The padding at the end of a record is shorter than any code.
            guard position + length <= bitCount else { return }
            position += length
            guard maxCode >= code else { throw BookImportError.malformed("HUFF code out of range") }
            let index = (maxCode - code) >> UInt64(32 - length)
            guard index < UInt64(phrases.count) else { throw BookImportError.malformed("HUFF phrase index out of range") }
            try append(phrase: Int(index), to: &output, limit: end - output.count, depth: depth)
        }
    }

    private mutating func append(phrase index: Int, to output: inout [UInt8], limit: Int, depth: Int) throws(BookImportError) {
        let phrase = phrases[index]
        switch phrase.state {
        case .stored:
            output.append(contentsOf: bytes(of: phrase).prefix(limit))
        case .expanded:
            output.append(contentsOf: expansions[phrase.start].prefix(limit))
        case .expanding:
            throw BookImportError.malformed("HUFF phrase refers to itself")
        case .compressed:
            guard depth < Self.maxDepth else { throw BookImportError.malformed("HUFF phrases nested too deep") }
            expansionBudget -= Int(phrase.length)
            guard expansionBudget >= 0 else { throw BookImportError.malformed("HUFF phrases overlap") }
            phrases[index].state = .expanding
            var expanded: [UInt8] = []
            try decode(bytes(of: phrase), into: &expanded, limit: Self.maxPhraseLength, depth: depth + 1)
            expandedBytes += expanded.count
            guard expandedBytes <= Self.maxExpandedBytes else {
                throw BookImportError.malformed("HUFF phrases expand too far")
            }
            phrases[index].start = expansions.count
            phrases[index].state = .expanded
            expansions.append(expanded)
            output.append(contentsOf: expanded.prefix(limit))
        }
    }

    /// A phrase's bytes as the dictionary holds them.
    private func bytes(of phrase: Phrase) -> ArraySlice<UInt8> {
        dictionaries[Int(phrase.dictionary)][phrase.start..<(phrase.start + Int(phrase.length))]
    }

    /// The 32 bits of the stream starting at `bit`, zeros past its end.
    private static func peek32(_ input: ArraySlice<UInt8>, bit: Int) -> UInt64 {
        let byteIndex = input.startIndex + (bit >> 3)
        var value: UInt64 = 0
        for offset in 0..<5 {
            let index = byteIndex + offset
            value = value << 8 | UInt64(index < input.endIndex ? input[index] : 0)
        }
        return (value >> UInt64(8 - (bit & 7))) & 0xFFFF_FFFF
    }
}
