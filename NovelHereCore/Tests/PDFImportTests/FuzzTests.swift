import CoreModel
import Foundation
import Testing
@testable import PDFImport

/// Damaged files throw or read; they never crash or hang. Every book that opens keeps the
/// model's promises: at least one chapter, normalized text, runs and entries in range.
@Suite(.serialized) struct FuzzTests {
    /// A small PDF written by hand with uncompressed content, so that mutations land in
    /// text operators, sizes, fonts, colors, the page tree and the outline rather than in
    /// compressed bytes. `cyclicOutline` makes the second bookmark point back at the first.
    static func handWritten(cyclicOutline: Bool = false) -> Data {
        let page1 = """
            BT /F2 18 Tf 120 540 Td (Chapter One) Tj ET
            BT /F1 9 Tf 180 575 Td (A HAND MADE BOOK) Tj ET
            BT /F1 11 Tf 72 500 Td (The quick brown fox jumps over the lazy dog and then the) Tj
            -22 -14 Td (rest of the line runs on to the next one, where a hyphen-) Tj
            0 -14 Td (ation waits; some ) Tj 1 0 0 rg (red) Tj 0 g ( words and a marker) Tj 5 Ts /F1 7 Tf (2) Tj 0 Ts /F1 11 Tf (.) Tj
            0 -28 Td /F3 11 Tf (An italic paragraph starts here and ends here.) Tj ET
            BT /F1 9 Tf 195 30 Td (1) Tj ET
            """
        let page2 = """
            BT /F1 9 Tf 180 575 Td (A HAND MADE BOOK) Tj ET
            BT /F2 14 Tf 150 520 Td (Chapter Two) Tj ET
            BT /F1 11 Tf 2 Tr 72 480 Td (Outlined text, then a word ) Tj 0 Tr 3 Tz (squeezed) Tj 100 Tz ET
            BT /F1 9 Tf 195 30 Td (2) Tj ET
            """
        let secondNext = cyclicOutline ? "/Next 10 0 R" : ""
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R /Outlines 7 0 R >>",
            "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 600] /Contents 5 0 R /Resources << /Font << /F1 8 0 R /F2 9 0 R /F3 12 0 R >> >> >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 600] /Rotate 90 /Contents 6 0 R /Resources << /Font << /F1 8 0 R /F2 9 0 R >> >> >>",
            "<< /Length \(page1.utf8.count) >>\nstream\n\(page1)\nendstream",
            "<< /Length \(page2.utf8.count) >>\nstream\n\(page2)\nendstream",
            "<< /Type /Outlines /First 10 0 R /Last 11 0 R /Count 2 >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Times-Bold >>",
            "<< /Title (One) /Parent 7 0 R /Next 11 0 R /Dest [3 0 R /XYZ 0 560 0] >>",
            "<< /Title (Two) /Parent 7 0 R /Prev 10 0 R \(secondNext) /Dest [4 0 R /Fit] >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Times-Italic >>",
        ]
        var text = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(text.utf8.count)
            text += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = text.utf8.count
        text += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { text += String(format: "%010d 00000 n \n", offset) }
        text += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(text.utf8)
    }

    /// Opens the file and reads everything a library would; checks the model's promises.
    static func exercise(_ data: Data) {
        _ = try? PDFFixtures.withFile(data) { url in
            guard let book = try? PDFBook(url: url) else { return }
            let count = book.chapterCount
            #expect(count >= 1)
            for index in 0..<count {
                guard let chapter = try? book.chapter(at: index) else {
                    Issue.record("chapter \(index) of \(count) threw")
                    continue
                }
                let length = chapter.text.utf16.count
                #expect(TextNormalizer.isNormalized(chapter.text))
                #expect(chapter.styleRuns.allSatisfy { $0.range.lowerBound >= 0 && $0.range.upperBound <= length && !$0.range.isEmpty })
            }
            for entry in book.toc {
                #expect(entry.chapterIndex >= 0 && entry.chapterIndex < count && entry.utf16Offset >= 0 && entry.level >= 0)
            }
            #expect((0...1).contains(book.textlessPageRatio))
            _ = try? book.resource(named: PDFBook.coverResourceName)
        }
    }

    static func mutated(_ original: [UInt8], using random: inout SeededGenerator) -> [UInt8] {
        var bytes = original
        let interesting = Array("0123456789 -.()<>[]/\\%RTfjJdD\n".utf8) + [0, 0xFF, 0x80]
        for _ in 0..<Int.random(in: 1...12, using: &random) where !bytes.isEmpty {
            let at = Int.random(in: 0..<bytes.count, using: &random)
            switch Int.random(in: 0..<6, using: &random) {
            case 0: bytes[at] ^= UInt8.random(in: 1...255, using: &random)
            case 1: bytes[at] = interesting[Int.random(in: 0..<interesting.count, using: &random)]
            case 2: bytes.insert(interesting[Int.random(in: 0..<interesting.count, using: &random)], at: at)
            case 3: bytes.removeSubrange(at..<min(bytes.count, at + Int.random(in: 1...64, using: &random)))
            case 4:
                let end = min(bytes.count, at + Int.random(in: 1...64, using: &random))
                bytes.insert(contentsOf: bytes[at..<end], at: Int.random(in: 0...bytes.count, using: &random))
            default:
                // A number made huge, negative or fractional.
                let digits = Array(["99999999", "-1", "0.0001", "1e308", "-0"].randomElement(using: &random)!.utf8)
                bytes.replaceSubrange(at..<min(bytes.count, at + 1), with: digits)
            }
        }
        return bytes
    }

    @Test(.timeLimit(.minutes(5))) func mutatedHandWrittenFiles() {
        var random = SeededGenerator(seed: 0x0005_EED0_F00D)
        let original = [UInt8](Self.handWritten())
        Self.exercise(Data(original))
        for _ in 0..<150 {
            Self.exercise(Data(Self.mutated(original, using: &random)))
        }
    }

    @Test(.timeLimit(.minutes(5))) func mutatedGeneratedBooks() throws {
        var random = SeededGenerator(seed: 0x0000_0BAD_F11E)
        let original = try [UInt8](ChapterTests.outlinedBook().data)
        for _ in 0..<40 {
            Self.exercise(Data(Self.mutated(original, using: &random)))
        }
    }

    @Test(.timeLimit(.minutes(5))) func truncatedFiles() throws {
        var random = SeededGenerator(seed: 0x7E57_CA5E)
        for original in [Self.handWritten(), try FormattingTests.formattedBook()] {
            for _ in 0..<60 {
                Self.exercise(original.prefix(Int.random(in: 0..<original.count, using: &random)))
            }
        }
    }

    /// The hand-written file reads as intended before it is mutated, and an outline that
    /// loops back on itself ends.
    @Test(.timeLimit(.minutes(1))) func handWrittenFilesRead() throws {
        for cyclic in [false, true] {
            try PDFFixtures.withBook(Self.handWritten(cyclicOutline: cyclic)) { book in
                // The running head of page 1 has no twin (page 2 is turned, its head
                // elsewhere): it stays, as text before the first bookmark.
                #expect(book.chapterCount == 3)
                #expect(try book.chapter(at: 0).text == "A HAND MADE BOOK")
                let first = try book.chapter(at: 1)
                #expect(first.text.hasPrefix("Chapter One\nThe quick brown fox"))
                #expect(first.text.contains("hyphenation waits; some red words and a marker2"))
                #expect(first.text.hasSuffix("\nAn italic paragraph starts here and ends here."))
                let second = try book.chapter(at: 2)
                #expect(second.text.contains("Chapter Two"))
                #expect(book.toc.prefix(2).map(\.title) == ["One", "Two"])
            }
        }
    }
}
