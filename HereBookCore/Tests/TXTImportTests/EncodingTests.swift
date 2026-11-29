import Foundation
import Testing
import CoreModel
@testable import TXTImport

private func cfEncoding(_ encoding: CFStringEncodings) -> String.Encoding {
    String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(encoding.rawValue)))
}

private let utf8BOM = Data([0xEF, 0xBB, 0xBF])
private let utf16LEBOM = Data([0xFF, 0xFE])
private let utf16BEBOM = Data([0xFE, 0xFF])

/// Opens `data` as a book and checks the encoding decision and that no text was lost.
private func expectRoundTrip(
    _ data: Data,
    of text: String,
    encoding: String.Encoding,
    source: TXTEncodingDetection.Source,
    sourceLocation: SourceLocation = #_sourceLocation
) throws {
    let directory = try TemporaryDirectory()
    let book = try TXTBook(url: directory.write(data))
    #expect(book.encoding == encoding, sourceLocation: sourceLocation)
    #expect(book.encodingDetection.source == source, sourceLocation: sourceLocation)
    #expect(!book.hadInvalidBytes, sourceLocation: sourceLocation)
    #expect(try book.fullText().isIdentical(to: TextNormalizer.normalize(text)), sourceLocation: sourceLocation)
}

@Suite struct EncodingDetectionTests {
    @Test func utf8WithoutBOMIsProvenNotGuessed() throws {
        try expectRoundTrip(Data(Sample.simplified.utf8), of: Sample.simplified, encoding: .utf8, source: .validUTF8)
        #expect(!TXTEncoding.detect(Data(Sample.simplified.utf8)).isGuess)
    }

    @Test func pureASCIIIsUTF8() throws {
        try expectRoundTrip(Data(Sample.english.utf8), of: Sample.english, encoding: .utf8, source: .validUTF8)
    }

    @Test func utf8WithBOM() throws {
        try expectRoundTrip(utf8BOM + Data(Sample.simplified.utf8), of: Sample.simplified, encoding: .utf8, source: .byteOrderMark)
    }

    @Test func utf16WithBOM() throws {
        let little = try #require(Sample.simplified.data(using: .utf16LittleEndian))
        let big = try #require(Sample.simplified.data(using: .utf16BigEndian))
        try expectRoundTrip(utf16LEBOM + little, of: Sample.simplified, encoding: .utf16LittleEndian, source: .byteOrderMark)
        try expectRoundTrip(utf16BEBOM + big, of: Sample.simplified, encoding: .utf16BigEndian, source: .byteOrderMark)
    }

    @Test func utf16WithoutBOMIsGuessed() throws {
        for text in [Sample.simplified, Sample.traditional, Sample.english] {
            let little = try #require(text.data(using: .utf16LittleEndian))
            let big = try #require(text.data(using: .utf16BigEndian))
            try expectRoundTrip(little, of: text, encoding: .utf16LittleEndian, source: .heuristic)
            try expectRoundTrip(big, of: text, encoding: .utf16BigEndian, source: .heuristic)
            #expect(TXTEncoding.detect(little).isGuess)
        }
    }

    @Test func utf32WithBOM() throws {
        let little = try #require(Sample.simplified.data(using: .utf32LittleEndian))
        let big = try #require(Sample.simplified.data(using: .utf32BigEndian))
        try expectRoundTrip(Data([0xFF, 0xFE, 0, 0]) + little, of: Sample.simplified, encoding: .utf32LittleEndian, source: .byteOrderMark)
        try expectRoundTrip(Data([0, 0, 0xFE, 0xFF]) + big, of: Sample.simplified, encoding: .utf32BigEndian, source: .byteOrderMark)
    }

    @Test func utf16LEBOMFollowedByNULIsNotMistakenForUTF32() {
        // 6 bytes cannot be UTF-32; this is UTF-16 LE "\0A".
        let detection = TXTEncoding.detect(Data([0xFF, 0xFE, 0x00, 0x00, 0x41, 0x00]))
        #expect(detection.encoding == .utf16LittleEndian)
    }

    @Test func gb18030Simplified() throws {
        // Includes a character outside the BMP and one from CJK Extension A (four bytes in GB18030).
        let text = Sample.simplified + "\n　　生僻字：𠀀㐀龘。\n"
        let data = try #require(text.data(using: TXTEncoding.gb18030))
        try expectRoundTrip(data, of: text, encoding: TXTEncoding.gb18030, source: .heuristic)
        #expect(TXTEncoding.detect(data).isGuess)
    }

    @Test func gbkAndGB2312FilesOpenAsGB18030() throws {
        // 镕 and 喆 exist in GBK but not in GB2312.
        let gbk = try #require(Sample.simplified.data(using: cfEncoding(.GBK_95)))
        try expectRoundTrip(gbk, of: Sample.simplified, encoding: TXTEncoding.gb18030, source: .heuristic)

        let plain = Sample.simplified.replacingOccurrences(of: "朱镕和陶喆", with: "他们")
        let gb2312 = try #require(plain.data(using: cfEncoding(.EUC_CN)))
        try expectRoundTrip(gb2312, of: plain, encoding: TXTEncoding.gb18030, source: .heuristic)
    }

    @Test func traditionalTextInGB18030() throws {
        let data = try #require(Sample.traditional.data(using: TXTEncoding.gb18030))
        try expectRoundTrip(data, of: Sample.traditional, encoding: TXTEncoding.gb18030, source: .heuristic)
    }

    @Test func big5Traditional() throws {
        let plainBig5 = try #require(Sample.traditional.data(using: cfEncoding(.big5)))
        try expectRoundTrip(plainBig5, of: Sample.traditional, encoding: TXTEncoding.big5, source: .heuristic)

        // Characters from the vendor extensions (not in plain Big5) still decode.
        let extended = Sample.traditional + "\n　　他住在那裏，日子過得恒常。\n"
        let data = try #require(extended.data(using: TXTEncoding.big5))
        try expectRoundTrip(data, of: extended, encoding: TXTEncoding.big5, source: .heuristic)
    }

    @Test func shortLegacyFiles() throws {
        let simplified = "你好，世界。这是一个很短的文件。\n"
        let traditional = "這個檔案很短，只有一行繁體中文。\n"
        try expectRoundTrip(try #require(simplified.data(using: TXTEncoding.gb18030)), of: simplified, encoding: TXTEncoding.gb18030, source: .heuristic)
        try expectRoundTrip(try #require(traditional.data(using: TXTEncoding.big5)), of: traditional, encoding: TXTEncoding.big5, source: .heuristic)
    }

    @Test func legacyTextAfterALongASCIIHeader() throws {
        // The sample for the legacy detector must reach the first non-ASCII text.
        let header = String(repeating: "Downloaded from an example site. Enjoy reading!\r\n", count: 4_000)
        let text = header + Sample.traditional
        let data = try #require(text.data(using: TXTEncoding.big5))
        #expect(data.count > 150_000)
        try expectRoundTrip(data, of: text, encoding: TXTEncoding.big5, source: .heuristic)
    }

    @Test func largeLegacyFilesDecodeLikeSmallOnes() throws {
        let text = "第一章 开始\n" + Sample.rawBody(totalLength: 300_000, seed: 7)
        let data = try #require(text.data(using: TXTEncoding.gb18030))
        try expectRoundTrip(data, of: text, encoding: TXTEncoding.gb18030, source: .heuristic)
    }
}

@Suite struct DamagedAndManualEncodingTests {
    @Test func utf8WithAFewBadBytesStaysUTF8() throws {
        let body = Sample.rawBody(totalLength: 3_000, seed: 1)
        var data = Data("第一行完好。\n".utf8)
        data.append(contentsOf: [0xFF, 0xFE])
        data.append(Data(("\n" + body).utf8))
        data.append(contentsOf: [0xE4, 0xBD])   // truncated final character

        let detection = TXTEncoding.detect(data)
        #expect(detection.encoding == .utf8)
        #expect(detection.source == .heuristic)

        let directory = try TemporaryDirectory()
        let book = try TXTBook(url: directory.write(data))
        #expect(book.encoding == .utf8)
        #expect(book.hadInvalidBytes)
        let text = try book.fullText()
        #expect(text.hasPrefix("第一行完好。\n"))
        #expect(text.contains("\u{FFFD}"))
        // Everything between the damaged spots survived.
        #expect(text.contains(TextNormalizer.normalize(body)))
    }

    @Test func gb18030WithDamagedBytesKeepsEveryOtherLine() throws {
        let lines = Sample.paragraphs(totalLength: 200_000, seed: 3)
        let text = lines.joined(separator: "\n") + "\n"
        var data = try #require(text.data(using: TXTEncoding.gb18030))
        // Break one character at the start of a line in the middle of the file.
        let middle = try #require(data[(data.count / 2)...].firstIndex(of: 0x0A)) + 1
        data[middle] = 0xFF
        data[middle + 1] = 0xFF

        let directory = try TemporaryDirectory()
        let book = try TXTBook(url: directory.write(data))
        #expect(book.encoding == TXTEncoding.gb18030)
        #expect(book.hadInvalidBytes)

        let decodedLines = try book.fullText().split(separator: "\n").map(String.init)
        #expect(decodedLines.count == lines.count)
        let different = zip(decodedLines, lines).filter { !$0.isIdentical(to: $1) }
        #expect(different.count == 1)
        let damaged = try #require(different.first)
        #expect(damaged.0.hasPrefix("\u{FFFD}"))
        // Only the first character of that line was lost.
        #expect(damaged.0.dropFirst().elementsEqual(damaged.1.dropFirst()))
    }

    @Test func damagedLegacyLinesLoseOnlyTheDamagedCharacters() throws {
        func decode(_ pieces: [Data], as encoding: String.Encoding) -> String? {
            TXTEncoding.decode(pieces.reduce(Data(), +), as: encoding)?.text
        }
        func gb(_ text: String) throws -> Data { try #require(text.data(using: TXTEncoding.gb18030)) }
        func big5(_ text: String) throws -> Data { try #require(text.data(using: TXTEncoding.big5)) }

        // A stray byte that can never start a character: the next character survives.
        #expect(try decode([gb("你𠀀"), Data([0xFF]), gb("好的\n下一行\n")], as: TXTEncoding.gb18030) == "你𠀀\u{FFFD}好的\n下一行\n")
        // A lead byte whose partner was replaced by ASCII keeps the ASCII character.
        #expect(try decode([gb("你"), Data([0xB0, 0x20]), gb("好\n")], as: TXTEncoding.gb18030) == "你\u{FFFD} 好\n")
        // A character cut off by the end of the line.
        #expect(try decode([gb("你好"), Data([0xC4, 0x0A]), gb("下一行\n")], as: TXTEncoding.gb18030) == "你好\u{FFFD}\n下一行\n")
        // Four-byte forms next to damage, and a run of bad bytes collapsing to one mark.
        #expect(try decode([gb("㐀"), Data([0xFF, 0xFF, 0x80]), gb("𠀀龘")], as: TXTEncoding.gb18030) == "㐀\u{FFFD}𠀀龘")
        #expect(try decode([big5("風起"), Data([0xFF]), big5("雲湧\n")], as: TXTEncoding.big5) == "風起\u{FFFD}雲湧\n")
        #expect(try TXTEncoding.decode(gb("你") + Data([0xFF]), as: TXTEncoding.gb18030)?.hadInvalidBytes == true)
        #expect(try TXTEncoding.decode(gb("你好"), as: TXTEncoding.gb18030)?.hadInvalidBytes == false)
    }

    @Test func manualOverrideWins() throws {
        let directory = try TemporaryDirectory()
        // Big5 bytes are also valid GB18030: the forced choice opens (as mojibake) without complaint.
        let data = try #require(Sample.traditional.data(using: TXTEncoding.big5))
        let forcedGB = try TXTBook(url: directory.write(data), options: .init(encoding: TXTEncoding.gb18030))
        #expect(forcedGB.encoding == TXTEncoding.gb18030)
        #expect(forcedGB.encodingDetection.source == .manual)
        #expect(!forcedGB.encodingDetection.isGuess)
        #expect(try !forcedGB.fullText().contains("風起雲湧"))

        let forcedBig5 = try TXTBook(url: directory.write(data), options: .init(encoding: TXTEncoding.big5))
        #expect(forcedBig5.encodingDetection.source == .manual)
        #expect(try forcedBig5.fullText().isIdentical(to: TextNormalizer.normalize(Sample.traditional)))
    }

    @Test func manualOverrideWithWrongEncodingStillOpens() throws {
        let directory = try TemporaryDirectory()
        let data = try #require(Sample.simplified.data(using: TXTEncoding.gb18030))
        let book = try TXTBook(url: directory.write(data), options: .init(encoding: .utf8))
        #expect(book.encoding == .utf8)
        #expect(book.hadInvalidBytes)
        #expect(try book.fullText().contains("\u{FFFD}"))
    }

    @Test func manualUTF16OverrideSkipsItsBOM() throws {
        let directory = try TemporaryDirectory()
        let data = utf16LEBOM + (try #require(Sample.simplified.data(using: .utf16LittleEndian)))
        let book = try TXTBook(url: directory.write(data), options: .init(encoding: .utf16LittleEndian))
        #expect(try book.fullText().isIdentical(to: TextNormalizer.normalize(Sample.simplified)))
    }

    @Test func manualChoicesAreAllDecodable() throws {
        for encoding in TXTEncoding.manualChoices {
            let data = try #require("abc 中文\n".data(using: encoding))
            #expect(TXTEncoding.decode(data, as: encoding)?.text == "abc 中文\n")
        }
    }
}

@Suite struct RejectedFilesTests {
    private func expectRejected(_ data: Data, as expected: BookImportError, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let directory = try TemporaryDirectory()
        let url = try directory.write(data, named: "garbage.txt")
        #expect(throws: expected, sourceLocation: sourceLocation) { try TXTBook(url: url) }
    }

    @Test func randomBytesAreRejected() throws {
        for seed in 1...8 as ClosedRange<UInt64> {
            var rng = SplitMix64(seed: seed)
            let size = seed % 2 == 0 ? 4_096 : 200_001
            let data = Data((0..<size).map { _ in UInt8.random(in: 0...255, using: &rng) })
            try expectRejected(data, as: .encodingUndetermined)
        }
    }

    @Test func binaryFormatsAreRejected() throws {
        var rng = SplitMix64(seed: 99)
        let noise = Data((0..<20_000).map { _ in UInt8.random(in: 0...255, using: &rng) })
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0x0D, 0x49, 0x48, 0x44, 0x52]) + noise
        let zip = Data([0x50, 0x4B, 0x03, 0x04, 0x14, 0, 0, 0, 0x08, 0]) + noise
        try expectRejected(png, as: .encodingUndetermined)
        try expectRejected(zip, as: .encodingUndetermined)
        try expectRejected(Data(repeating: 0, count: 10_000), as: .encodingUndetermined)
    }

    @Test func emptyAndBlankFilesHaveNoText() throws {
        try expectRejected(Data(), as: .malformed("no text"))
        try expectRejected(Data(" \r\n\t\r\n　　\n".utf8), as: .malformed("no text"))
    }

    @Test func missingFileIsUnreadable() throws {
        let directory = try TemporaryDirectory()
        #expect(throws: BookImportError.unreadable) {
            try TXTBook(url: directory.url.appendingPathComponent("nothing.txt"))
        }
        // A directory is not a readable file either.
        #expect(throws: BookImportError.unreadable) { try TXTBook(url: directory.url) }
    }
}

@Suite struct UTF8ScanTests {
    private func scan(_ bytes: [UInt8]) -> TXTEncoding.UTF8Scan {
        Data(bytes).withUnsafeBytes { TXTEncoding.scanUTF8($0) }
    }

    @Test func acceptsWellFormedSequences() {
        let result = scan(Array("aé中😀".utf8))
        #expect(result.invalid == 0)
        #expect(result.multibyte == 3)
        #expect(result.firstNonASCII == 1)
    }

    @Test func rejectsOverlongSurrogateAndOutOfRangeForms() {
        #expect(scan([0xC0, 0xAF]).invalid > 0)               // overlong "/"
        #expect(scan([0xE0, 0x80, 0xAF]).invalid > 0)         // overlong
        #expect(scan([0xED, 0xA0, 0x80]).invalid > 0)         // surrogate U+D800
        #expect(scan([0xF4, 0x90, 0x80, 0x80]).invalid > 0)   // above U+10FFFF
        #expect(scan([0xE4, 0xBD]).invalid > 0)               // truncated
        #expect(scan([0x80]).invalid == 1)                    // stray continuation
    }

    @Test func countsNULs() {
        #expect(scan([0x41, 0x00, 0x42, 0x00]).nulls == 2)
    }
}
