import CoreModel
import Foundation
import Testing
@testable import MOBIImport

@Suite struct PalmDOCTests {
    private func decompress(_ bytes: [UInt8], limit: Int = 1 << 20) throws -> [UInt8] {
        var output: [UInt8] = []
        try PalmDOCCompression.decompress(bytes[...], into: &output, limit: limit)
        return output
    }

    @Test func decodesEachKindOfByte() throws {
        // A literal, a run of two raw bytes, "space + letter", and a back-reference of
        // distance 3 and length 5, which copies bytes it writes itself.
        let input: [UInt8] = [0x41, 0x02, 0xE6, 0x97, 0xC2, 0x80, 3 << 3 | (5 - 3)]
        #expect(try decompress(input) == [0x41, 0xE6, 0x97, 0x20, 0x42, 0x97, 0x20, 0x42, 0x97, 0x20])
    }

    @Test func backReferencesMayOverlapWhatTheyWrite() throws {
        // "ab" then distance 2, length 6: "ababab" more.
        let pair = 0x8000 | 2 << 3 | (6 - 3)
        #expect(try decompress([0x61, 0x62, UInt8(pair >> 8), UInt8(pair & 0xFF)]) == Array("abababab".utf8))
    }

    @Test func roundTripsTheEncodersOutput() throws {
        var rng = SplitMix64(seed: 7)
        for _ in 0..<50 {
            let alphabet = Array("abc  汉字\u{1}\u{9}\n<p>".utf8)
            let input = (0..<Int.random(in: 0...4096, using: &rng)).map { _ in alphabet.randomElement(using: &rng) ?? 0 }
            #expect(try decompress(PalmDOCEncoder.compress(input)) == input)
        }
    }

    @Test func refusesAReferenceBeforeTheRecord() {
        #expect(throws: BookImportError.self) { try decompress([0x80, 0x18]) }
    }

    @Test func stopsAtTheLimitAndAtACutPair() throws {
        #expect(try decompress(Array("abcdef".utf8), limit: 3) == Array("abc".utf8))
        #expect(try decompress([0x41, 0x80]) == [0x41])
        // A raw run longer than what is left.
        #expect(try decompress([0x08, 0x41]) == [0x41])
    }
}

@Suite struct TrailingEntryTests {
    @Test func stripsSizedEntriesThenTheMultibyteOverlap() {
        // Text, a 2-byte overlap with its count byte, then two sized entries: the one for
        // bit 2 (4 bytes), then the one for bit 1, last (3 bytes).
        let record: [UInt8] = Array("text".utf8) + [0x80, 0x81, 0x02] + [9, 9, 9, 0x84] + [7, 7, 0x83]
        #expect(TrailingEntries.textLength(of: record, flags: 0b111) == 4)
        #expect(TrailingEntries.textLength(of: record, flags: 0) == record.count)
    }

    @Test func readsMultiByteSizes() {
        // A 130-byte entry: its size takes two bytes, the first marked.
        let entry = [UInt8](repeating: 0, count: 128) + backwardVarint(130)
        #expect(entry.count == 130)
        #expect(TrailingEntries.textLength(of: Array("ab".utf8) + entry, flags: 0b10) == 2)
    }

    @Test func neverGoesBelowZero() {
        #expect(TrailingEntries.textLength(of: [0xFF], flags: 0xFFFF) == 0)
        #expect(TrailingEntries.textLength(of: [], flags: 0b11) == 0)
    }
}

@Suite struct HuffCDICTests {
    private static let sample = Array((String(repeating: "第一章 汉字测试 Chapter text, words and words. ", count: 120)
        + "Ending with something else entirely: 0123456789 ~!@#").utf8)

    @Test func roundTripsAcrossSeveralDictionaryRecords() throws {
        let encoder = HuffCDICEncoder(training: Self.sample)
        let records = encoder.records()
        #expect(records.count >= 3)   // HUFF and at least two CDIC records
        #expect(encoder.compressedPhraseUses > 0)
        var decoder = try HuffCDICDecoder(huff: records[0], dictionaries: Array(records.dropFirst()))
        var start = 0
        var output: [UInt8] = []
        while start < Self.sample.count {
            let chunk = Array(Self.sample[start..<min(start + 4096, Self.sample.count)])
            try decoder.decompress(encoder.encode(chunk)[...], into: &output, limit: 1 << 20)
            start += 4096
        }
        #expect(output == Self.sample)
    }

    @Test func refusesDamagedTables() {
        let records = HuffCDICEncoder(training: Self.sample).records()
        #expect(throws: BookImportError.self) { try HuffCDICDecoder(huff: Array(records[0].prefix(100)), dictionaries: []) }
        #expect(throws: BookImportError.self) {
            try HuffCDICDecoder(huff: records[0], dictionaries: [Array(records[1].prefix(40))])
        }
        var notHuff = records[0]
        notHuff[0] = 0
        #expect(throws: BookImportError.self) { try HuffCDICDecoder(huff: notHuff, dictionaries: []) }
    }

    /// A HUFF record in which every code is 8 bits long: byte `c` is phrase `255 - c`.
    private static func flatHuff() -> [UInt8] {
        var record = Array("HUFF".utf8)
        record.appendUInt32(24)          // header length
        record.appendUInt32(24)          // the 256-entry table
        record.appendUInt32(24 + 1024)   // the lowest and highest code of each length
        record.appendUInt32(0)
        record.appendUInt32(0)
        for _ in 0..<256 { record.appendUInt32(0xFF88) }   // highest code 0xFF, 8 bits, final
        for _ in 0..<64 { record.appendUInt32(0) }
        return record
    }

    /// A CDIC record of 256 phrases: phrase 0 `first`, every other one `rest`, all of them
    /// the same bytes. Each phrase is its 16-bit header (the high bit marks it stored) and
    /// its bytes.
    private static func sharedDictionary(first: [UInt8], rest: [UInt8]) -> [UInt8] {
        var record = Array("CDIC".utf8)
        record.appendUInt32(16)
        record.appendUInt32(256)   // phrases in the book
        record.appendUInt32(8)     // bits of a phrase index this record covers
        record.appendUInt16(512)
        for _ in 1..<256 { record.appendUInt16(512 + first.count) }
        return record + first + rest
    }

    @Test func phrasesMayShareTheirBytes() throws {
        let stored = Array("shared".utf8)
        let dictionary = Self.sharedDictionary(first: [0x80, 0], rest: [0x80, UInt8(stored.count)] + stored)
        var decoder = try HuffCDICDecoder(huff: Self.flatHuff(), dictionaries: [dictionary])
        var output: [UInt8] = []
        try decoder.decompress([0xFF, 0x00, 0x01, 0xFF, 0xFE][...], into: &output, limit: 1 << 20)
        #expect(output == stored + stored + stored)
    }

    /// Each compressed phrase is expanded once, so a dictionary whose phrases are its own
    /// bytes costs at most its size in work. Phrases that all point at the same long one cost
    /// that phrase's length again for each of them, and are refused.
    @Test func compressedPhrasesThatOverlapAreRefused() throws {
        // Phrase 0 is empty; every other phrase is 32,000 codes of it.
        let codes = [UInt8](repeating: 0xFF, count: 32_000)
        let dictionary = Self.sharedDictionary(first: [0x80, 0], rest: [UInt8(codes.count >> 8), UInt8(codes.count & 0xFF)] + codes)
        var decoder = try HuffCDICDecoder(huff: Self.flatHuff(), dictionaries: [dictionary])
        var output: [UInt8] = []
        #expect(throws: BookImportError.malformed("HUFF phrases overlap")) {
            try decoder.decompress((0..<255).map { UInt8(254 - $0) }[...], into: &output, limit: 1 << 20)
        }
        #expect(output.isEmpty)
    }

    @Test func storedPhrasesReadAsCompressedNeverTrap() throws {
        let encoder = HuffCDICEncoder(training: Self.sample)
        var records = encoder.records()
        // Mark every phrase of the first dictionary record compressed: some will refer to
        // themselves or nest without end; decoding must throw or stop, never trap.
        var cdic = records[1]
        let count = min(1 << HuffCDICEncoder.bitsPerDictionary, cdic.uint32(at: 8) ?? 0)
        for index in 0..<count {
            guard let offset = cdic.uint16(at: 16 + 2 * index), let header = cdic.uint16(at: 16 + offset) else { continue }
            cdic.setUInt16(header & 0x7FFF, at: 16 + offset)
        }
        records[1] = cdic
        var decoder = try HuffCDICDecoder(huff: records[0], dictionaries: Array(records.dropFirst()))
        var output: [UInt8] = []
        _ = try? decoder.decompress(encoder.encode(Array(Self.sample.prefix(4096)))[...], into: &output, limit: 1 << 20)
        #expect(output.count <= 1 << 20)
    }
}
