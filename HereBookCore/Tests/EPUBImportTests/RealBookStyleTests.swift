import Foundation
import Testing
import CoreModel
@testable import EPUBImport

/// The owner's test book (decision 70's example), when it is on this machine: its style
/// sheet's formatting comes through, and nothing but the style runs depends on it.
@Suite struct RealBookStyleTests {
    static var isAvailable: Bool { LocalTestBook.isAvailable }

    /// Every chapter, converted with the book's style sheets.
    static func chapters(of book: EPUBBook) throws -> [ConvertedDocument] {
        try (0..<book.chapterCount).map { try book.convert(at: $0) }
    }

    @Test(.enabled(if: RealBookStyleTests.isAvailable))
    func theStyleSheetsChangeOnlyTheRuns() throws {
        let book = try EPUBBook(url: LocalTestBook.url)
        var digest = Digest()
        var structure = Digest()
        var differing = 0
        for index in 0..<book.chapterCount {
            let styled = try book.convert(at: index)
            let plain = try book.convert(at: index, linkingStylesheets: false)
            #expect(styled.text == plain.text, "chapter \(index)")
            #expect(styled.attachments == plain.attachments, "chapter \(index)")
            #expect(styled.anchors == plain.anchors, "chapter \(index)")
            #expect(styled.structureRuns == plain.structureRuns, "chapter \(index)")
            if styled.styleRuns != plain.styleRuns { differing += 1 }
            digest.add(styled)
            structure.add(structureOf: styled)
        }
        #expect(differing > 500)
        // Text, attachments and anchors of every chapter, and the heading, emphasis and strong
        // runs: both as the converter of 6870fe5 gave them, before the book's styles were read
        // (measured 2026-12-01 and 2026-12-02), then with the import changes of decision 106
        // (soft hyphens dropped, list numbers, the centered mark for <hr>; measured 2026-12-08:
        // with those commits reverted the old values still came out).
        #expect(digest.hex == "dca2b1a0b1e38faf")
        #expect(structure.hex == "dd0b488dc505f764")
    }

    /// Found by the runs' kinds and where they lie, not by the book's words: its text is
    /// copyrighted and stays out of the repository. Only generic labels (chapter numbers, the
    /// volume and end marks) are looked for.
    @Test(.enabled(if: RealBookStyleTests.isAvailable))
    func theBooksFormattingComesThrough() throws {
        let book = try EPUBBook(url: LocalTestBook.url)
        let chapters = try Self.chapters(of: book)
        func chapter(containing needle: String) throws -> ConvertedDocument {
            try #require(chapters.first { $0.text.contains(needle) }, "\(needle)")
        }
        let allRuns = chapters.flatMap { document in document.styleRuns.map { (document: document, run: $0) } }
        func runs(of kind: RunKind) -> [(document: ConvertedDocument, run: ChapterContent.StyleRun)] {
            allRuns.filter { $0.run.kind == kind }
        }

        // Chapter headings (h2.head): the number is in div.biaoti1 (white, on a picture), the
        // title in "div.biaoti2 p" (black); the heading centers both. The h2.head rule's
        // #b50a02 is overridden for all of the text, as in a browser. Their bold is the
        // sheet's, which is not kept inside a heading: the reader sets headings in its own.
        let ninth = try chapter(containing: "第9章\n")
        #expect(ninth.kinds(at: "第9章") == [.alignment(.center), color(0xFFFFFF)])
        let titleStart = try #require(ninth.range(of: "第9章\n")).upperBound
        let titleEnd = ninth.text.utf16.dropFirst(titleStart).firstIndex(of: 0x0A).map {
            ninth.text.utf16.distance(from: ninth.text.utf16.startIndex, to: $0)
        } ?? ninth.text.utf16.count
        #expect(ninth.styleRuns.filter { $0.range.lowerBound <= titleStart && titleEnd <= $0.range.upperBound }
            .map(\.kind) == [.heading(level: 2), .alignment(.center)])
        let whiteNumbers = chapters.filter { document in
            document.styleRuns.contains { $0.kind == color(0xFFFFFF) && $0.range.lowerBound < 10 }
        }
        #expect(whiteNumbers.count >= 550)
        // #b50a02 is drawn on the volume pages and at the end.
        #expect(try chapter(containing: "第一卷").kinds(at: "第一卷").contains(color(0xB50A02)))
        #expect(try chapter(containing: "-全文完-").kinds(at: "-全文完-").contains(color(0xB50A02)))

        // span.num4 (#191970), span.num3 (#4169E1, around whole paragraphs) and span.num2
        // (#8b2b22): their colors, mostly at the body's size.
        for hex: UInt32 in [0x191970, 0x4169E1, 0x8B2B22] {
            let colored = runs(of: color(hex))
            let sized = colored.filter { document, run in
                document.styleRuns.contains { if case .textScale = $0.kind { $0.range.overlaps(run.range) } else { false } }
            }
            #expect(!colored.isEmpty, "\(String(hex, radix: 16))")
            #expect(sized.count * 2 < colored.count, "\(String(hex, radix: 16))")
            // All three are `font-weight: bold`: the book's bold, beside their color, where no
            // strong element already sets them bold. (A note inside one, span.mark, is set
            // lighter.)
            let bold = colored.filter { document, run in document.covers(run.range, with: [.bold, .strong]) }
            let ownBold = colored.filter { document, run in document.covers(run.range, with: [.bold]) }
            #expect(bold.count * 100 >= colored.count * 99, "\(String(hex, radix: 16)): \(bold.count) of \(colored.count)")
            #expect(ownBold.count * 10 >= colored.count * 9, "\(String(hex, radix: 16))")
        }
        // No bold or italic in a heading.
        #expect(!allRuns.contains { document, run in
            (run.kind == .bold || run.kind == .italic)
                && document.styleRuns.contains { if case .heading = $0.kind { $0.range.overlaps(run.range) } else { false } }
        })
        // span.num4's 1.05em is within the tolerance, as is every size that near the body's.
        #expect(!allRuns.contains { if case .textScale(let scale) = $0.run.kind { abs(scale - 1) <= 0.05 } else { false } })
        #expect(runs(of: color(0x4169E1)).contains { $0.document.coversWholeParagraphs($0.run.range) })
        // span.mark notes: 0.8 of the body text, inline and around a note paragraph.
        let notes = runs(of: .textScale(0.8))
        #expect(notes.contains { $0.document.coversWholeParagraphs($0.run.range) })
        #expect(notes.contains { !$0.document.coversWholeParagraphs($0.run.range) })
        // div.song-lyrics: a quotation ruled in #c0392b. span.comment-container: a box framed
        // in #ddd.
        #expect(!runs(of: .block(.quote, accent: ReaderColor(hex: 0xC0392B))).isEmpty)
        #expect(!runs(of: .block(.box, accent: ReaderColor(hex: 0xDDDDDD))).isEmpty)

        // Body text has none: most characters are in no run of the book's formatting.
        var characters = 0, colored = 0, formatted = 0
        for document in chapters {
            let count = document.text.utf16.count
            characters += count
            colored += document.styleRuns.filter {
                switch $0.kind {
                case .color, .textScale, .block: true
                default: false
                }
            }.reduce(0) { $0 + $1.range.count }
            var covered = IndexSet()
            for run in document.formattingRuns where run.kind != .emphasis && run.kind != .strong {
                covered.insert(integersIn: run.range.clamped(to: 0..<count))
            }
            formatted += covered.count
        }
        #expect(Double(colored) < 0.1 * Double(characters))
        #expect(Double(formatted) < 0.1 * Double(characters))

        let total = chapters.reduce(0) { $0 + $1.styleRuns.count }
        print("[RealBookStyle] style runs: \(total), characters with a color, size or block: \(colored) of \(characters)")
    }
}

extension ConvertedDocument {
    /// The heading, emphasis and strong runs: the elements', in order.
    var structureRuns: [ChapterContent.StyleRun] {
        styleRuns.filter {
            switch $0.kind {
            case .heading, .emphasis, .strong: true
            default: false
            }
        }
    }

    /// Every character of `range` but spaces and breaks is in a run of one of `kinds`.
    func covers(_ range: Range<Int>, with kinds: Set<RunKind>) -> Bool {
        var covered = IndexSet()
        for run in styleRuns where kinds.contains(run.kind) { covered.insert(integersIn: run.range) }
        let units = Array(text.utf16)
        return range.clamped(to: 0..<units.count).allSatisfy { offset in
            units[offset] == 0x20 || units[offset] == 0x0A || covered.contains(offset)
        }
    }

    /// `range` starts at a paragraph's start and ends at a paragraph's end.
    func coversWholeParagraphs(_ range: Range<Int>) -> Bool {
        let units = text.utf16
        let startsParagraph = range.lowerBound == 0
            || units[units.index(units.startIndex, offsetBy: range.lowerBound - 1)] == 0x0A
        let endsParagraph = range.upperBound == units.count
            || units[units.index(units.startIndex, offsetBy: range.upperBound)] == 0x0A
        return startsParagraph && endsParagraph
    }
}

/// FNV-1a over what the converter's text model holds besides the runs, chapter by chapter.
struct Digest {
    private var value: UInt64 = 0xCBF2_9CE4_8422_2325

    private mutating func add(bytes: some Sequence<UInt8>) {
        for byte in bytes {
            value ^= UInt64(byte)
            value &*= 0x0000_0100_0000_01B3
        }
    }

    mutating func add(_ document: ConvertedDocument) {
        add(bytes: document.text.utf8)
        for attachment in document.attachments {
            add(bytes: "\u{1}\(attachment.utf16Offset)\u{1}\(attachment.resourceName)\u{1}\(attachment.altText ?? "")".utf8)
        }
        for (id, offset) in document.anchors.sorted(by: { $0.key < $1.key }) {
            add(bytes: "\u{2}\(id)\u{2}\(offset)".utf8)
        }
        add(bytes: [0])
    }

    /// The heading, emphasis and strong runs, in a fixed order.
    mutating func add(structureOf document: ConvertedDocument) {
        let runs = document.styleRuns.compactMap { run -> (Int, Int, String)? in
            switch run.kind {
            case .heading(let level): (run.range.lowerBound, run.range.upperBound, "h\(level)")
            case .emphasis: (run.range.lowerBound, run.range.upperBound, "e")
            case .strong: (run.range.lowerBound, run.range.upperBound, "s")
            default: nil
            }
        }.sorted { ($0.0, -$0.1, $0.2) < ($1.0, -$1.1, $1.2) }
        for run in runs { add(bytes: "\(run.0) \(run.1) \(run.2);".utf8) }
        add(bytes: "|".utf8)
    }

    var hex: String { String(value, radix: 16) }
}
