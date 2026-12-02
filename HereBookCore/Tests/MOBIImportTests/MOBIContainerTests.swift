import CoreModel
import Foundation
import Testing
@testable import MOBIImport

@Suite struct MOBIContainerTests {
    @Test func sniffsBooksByTheirTypeAndCreator() {
        #expect(MOBIBook.matches(head: Fixtures.mobi6))
        #expect(MOBIBook.matches(head: Fixtures.kf8.prefix(68)))
        #expect(!MOBIBook.matches(head: Fixtures.kf8.prefix(67)))
        #expect(!MOBIBook.matches(head: MOBI6Fixture.section().data(typeCreator: "TEXtREAd")))
        #expect(!MOBIBook.matches(head: Data("PK\u{3}\u{4}".utf8)))
        #expect(!MOBIBook.matches(head: Data()))
    }

    @Test func recognizesTheKindleFormatsItRefuses() {
        #expect(MOBIBook.isUnsupportedKindleFormat(head: Data("TPZ0".utf8) + Data(count: 64)))
        #expect(MOBIBook.isUnsupportedKindleFormat(head: Data("CONT\u{2}\u{0}".utf8)))
        #expect(MOBIBook.isUnsupportedKindleFormat(head: Data([0xEA]) + Data("DRMION".utf8) + Data([0xEE])))
        #expect(!MOBIBook.isUnsupportedKindleFormat(head: Fixtures.mobi6))
    }

    @Test func refusesWhatIsNotAPalmDBBook() {
        #expect(throws: BookImportError.unsupportedFormat) {
            try openBook(MOBI6Fixture.section().data(typeCreator: "TEXtREAd"))
        }
        #expect(throws: BookImportError.unsupportedFormat) { try openBook(Data("TPZ0".utf8) + Data(count: 200)) }
        #expect(throws: BookImportError.unsupportedFormat) { try openBook(Data(count: 20)) }
        #expect(throws: BookImportError.unsupportedFormat) { try openBook(Data()) }
    }

    @Test func refusesEncryptedBooks() {
        var section = MOBI6Fixture.section()
        section.header.encryption = 2
        #expect(throws: BookImportError.drmProtected) { try openBook(section.data()) }
        section.header.encryption = 1
        #expect(throws: BookImportError.drmProtected) { try openBook(section.data()) }

        var drmFields = MOBI6Fixture.section()
        drmFields.header.drmOffset = 400
        drmFields.header.drmCount = 1
        #expect(throws: BookImportError.drmProtected) { try openBook(drmFields.data()) }

        // An encrypted KF8 half is not quietly swapped for the MOBI 6 half.
        var kf8 = Fixtures.kf8Half()
        kf8.header.encryption = 2
        #expect(throws: BookImportError.drmProtected) {
            try openBook(SectionWriter.combined(mobi6: MOBI6Fixture.section(), kf8: kf8))
        }
    }

    /// EXTH 121 kept after a KF8 half was stripped can name any record. An image's bytes
    /// 12...13 (a MOBI header's encryption field) are rarely zero, and they do not make the
    /// MOBI 6 book encrypted.
    @Test(arguments: [0, 1])
    func aBoundaryThatNamesNoKF8HeaderIsIgnored(image: Int) throws {
        var section = MOBI6Fixture.section()
        let record = try #require(section.records().firstIndex(of: MOBI6Fixture.images[image]))
        section.header.addEXTH(EXTHRecords.kf8Boundary, integer: record)
        let book = try openBook(section.data())
        #expect(!book.isKF8)
        #expect(book.chapterCount == 4)
    }

    @Test func refusesHeadersItCannotRead() {
        var compression = MOBI6Fixture.section()
        compression.header.compression = 3
        compression.textOptions.compression = .none
        // The section writer sets the compression from the options; break the record itself.
        var data = [UInt8](compression.data())
        let recordStart = data.uint32(at: 78) ?? 0
        data.setUInt16(3, at: recordStart)
        #expect(throws: BookImportError.malformed("compression 3")) { try openBook(Data(data)) }

        var encoding = MOBI6Fixture.section()
        encoding.header.encoding = 936
        #expect(throws: BookImportError.malformed("text encoding 936")) { try openBook(encoding.data()) }

        var noMOBI = [UInt8](Fixtures.mobi6)
        noMOBI.setUInt32(0, at: recordStart + 16)
        #expect(throws: BookImportError.malformed("no MOBI header")) { try openBook(Data(noMOBI)) }
    }

    @Test func aDamagedNCXCostsOnlyTheTableOfContents() throws {
        var section = MOBI6Fixture.section()
        section.indexes = section.indexes.map { index in
            var writer = index.writer
            writer.tags = []
            return (index.kind, writer)
        }
        let book = try openBook(section.data())
        #expect(book.chapterCount == 4)
        // The contents page stands in.
        #expect(book.toc.map(\.title) == ["Chapter One", "Chapter Two", "Part B"])
    }

    @Test func aMissingTextRecordIsReportedByTheChapters() throws {
        // Claim far more text, in far more records, than the file has.
        var data = [UInt8](MOBI6Fixture.section().data())
        let recordStart = data.uint32(at: 78) ?? 0
        data.setUInt32(10_000_000, at: recordStart + 4)
        data.setUInt16(60000, at: recordStart + 8)
        let book = try openBook(Data(data))
        #expect(book.chapterCount == 1)
        #expect(throws: BookImportError.self) { try book.chapter(at: 0) }
        #expect(book.toc.isEmpty)
        // The cover is still there: opening read no text.
        #expect(throws: Never.self) { try book.resource(named: book.metadata.coverResource ?? "") }
    }

    @Test func opensFromAFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hb-mobi-test-\(UUID().uuidString).azw3")
        try Fixtures.kf8.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let book = try MOBIBook(url: url)
        #expect(book.isKF8)
        #expect(book.chapterCount == 4)
        #expect(throws: BookImportError.unreadable) {
            try MOBIBook(url: url.appendingPathExtension("missing"))
        }
    }
}

@Suite struct MOBIIndexTests {
    @Test func readsValuesCountedInBytesAndStringsAcrossRecords() throws {
        var writer = IndexWriter(tags: [
            .init(tag: 1, valuesPerEntry: 1, mask: 3), .init(tag: 5, valuesPerEntry: 1, mask: 4), .endOfControlByte,
            .init(tag: 7, valuesPerEntry: 2, mask: 1), .endOfControlByte,
        ])
        writer.entriesPerRecord = 2
        var offsets: [Int] = []
        for number in 0..<5 {
            // Long labels, so the strings take two CNCX records.
            offsets.append(writer.cncxOffset(of: String(repeating: "标签\(number)", count: 4000)))
        }
        // Tag 1 with five values (more than its two control bits can count), tag 7 with one pair.
        writer.add(name: "first", [1: [1, 2, 300, 4, 5], 5: [offsets[0]], 7: [9, 10]])
        writer.add(name: "second", [1: [7], 5: [offsets[4]]])
        writer.add(name: "third", [7: [1, 2]])
        var section = MOBI6Fixture.section()
        section.indexes = [(.ncx, writer)]
        let data = section.data()
        let database = try PalmDatabase(data: data)
        let header = try MOBIHeader(record: try #require(database.record(0)))
        let index = try MOBIIndex(database: database, firstRecord: try #require(header.ncxIndex), encoding: .utf8)
        #expect(offsets[4] >> 16 >= 1)
        #expect(index.entries.map { index.name(of: $0) } == ["first", "second", "third"])
        #expect(index.entries[0].tags == [1: [1, 2, 300, 4, 5], 5: [offsets[0]], 7: [9, 10]])
        #expect(index.entries[1].tags == [1: [7], 5: [offsets[4]]])
        #expect(index.entries[2].tags == [7: [1, 2]])
        #expect(index.string(atCNCXOffset: offsets[4]) == String(repeating: "标签4", count: 4000))
        #expect(index.string(atCNCXOffset: 7 << 16) == nil)
    }

    /// A tag whose control bits are set but that has no values (a TAGX entry of 0 values per
    /// entry) costs the file nothing, so it must cost no memory either: it is not kept.
    @Test func tagsWithoutValuesAreNotKept() throws {
        var writer = IndexWriter(tags: [
            .init(tag: 1, valuesPerEntry: 1, mask: 1), .init(tag: 9, valuesPerEntry: 1, mask: 2),
            .init(tag: 10, valuesPerEntry: 1, mask: 12), .endOfControlByte,
        ])
        // Tag 10's 4 values do not fit its two bits: a byte count, here patched to 0.
        writer.add(name: "first", [1: [5], 9: [7], 10: [1, 2, 3, 4]])
        writer.add(name: "second", [1: [6]])
        var records = writer.records()
        // Tag 9 now has 0 values per entry.
        let tagx = try #require((0..<(records[0].count - 4)).first { records[0].hasMagic("TAGX", at: $0) })
        #expect(records[0][tagx + 16] == 9)
        records[0][tagx + 17] = 0
        // The entry: name length, name, control byte, tag 10's byte count, then the values.
        let entry = try #require((0..<records[1].count).first { records[1][$0...].starts(with: [5] + Array("first".utf8)) })
        #expect(records[1][entry + 7] == 0x80 | 4)
        records[1][entry + 7] = 0x80
        let database = try PalmDatabase(data: PalmDBWriter(records: [[0]] + records).data())
        let index = try MOBIIndex(database: database, firstRecord: 1, encoding: .utf8)
        #expect(index.entries.map { index.name(of: $0) } == ["first", "second"])
        #expect(index.entries[0].tags == [1: [5]])
        #expect(index.entries[1].tags == [1: [6]])
        #expect(index.entries[0].value(9) == nil && index.entries[0].value(10) == nil)
    }

    /// Skeletons that claim more fragments than the index has are read in time proportional
    /// to the fragments there are.
    @Test func skeletonsClaimingMissingFragmentsAreCheap() throws {
        var skeletons = IndexWriter(tags: IndexWriter.skeletonTags)
        skeletons.entriesPerRecord = 2000
        for number in 0..<100_000 {
            skeletons.add(name: "", [1: [KF8Layout.maxFragmentsPerPart, KF8Layout.maxFragmentsPerPart], 6: [number, 1, number, 1]])
        }
        var fragments = IndexWriter(tags: IndexWriter.fragmentTags)
        fragments.add(name: "0000000000", [3: [0], 4: [0], 6: [0, 1]])
        var section = SectionWriter()
        section.header.version = 8
        section.indexes = [(.skeleton, skeletons), (.fragment, fragments)]
        let database = try PalmDatabase(data: section.data())
        let header = try MOBIHeader(record: try #require(database.record(0)))
        let skeletonIndex = try MOBIIndex(database: database, firstRecord: try #require(header.skeletonIndex), encoding: .utf8)
        let fragmentIndex = try MOBIIndex(database: database, firstRecord: try #require(header.fragmentIndex), encoding: .utf8)
        var layout: KF8Layout?
        let time = try ContinuousClock().measure {
            layout = try KF8Layout(skeletons: skeletonIndex, fragments: fragmentIndex, flowLength: 200_000)
        }
        #expect(time < .seconds(5))
        #expect(layout?.parts.count == 100_000)
        #expect(layout?.parts.first?.fragments.count == 1)
        #expect(layout?.parts.last?.fragments.isEmpty == true)
    }

    @Test func reassemblesFragmentsInsertedOutOfOrder() throws {
        // A skeleton "<a></a>" with three fragments: "X" inserted first at offset 3, then "1"
        // before it at offset 3, then "2" at the very start.
        var skeletons = IndexWriter(tags: IndexWriter.skeletonTags)
        skeletons.add(name: "SKEL0000000000", [1: [3, 3], 6: [0, 7, 0, 7]])
        var fragments = IndexWriter(tags: IndexWriter.fragmentTags)
        fragments.add(name: "0000000003", [3: [0], 4: [0], 6: [0, 1]])
        fragments.add(name: "0000000003", [3: [0], 4: [1], 6: [1, 1]])
        fragments.add(name: "0000000000", [3: [0], 4: [2], 6: [2, 1]])
        var section = SectionWriter()
        section.header.version = 8
        section.indexes = [(.skeleton, skeletons), (.fragment, fragments)]
        let database = try PalmDatabase(data: section.data())
        let header = try MOBIHeader(record: try #require(database.record(0)))
        let layout = try KF8Layout(
            skeletons: try MOBIIndex(database: database, firstRecord: try #require(header.skeletonIndex), encoding: .utf8),
            fragments: try MOBIIndex(database: database, firstRecord: try #require(header.fragmentIndex), encoding: .utf8),
            flowLength: 10)
        let flow = Array("<a></a>X12".utf8)
        #expect(String(decoding: layout.assemble(0, from: flow[...]), as: UTF8.self) == "2<a>1X</a>")
        #expect(layout.parts.first?.span == 0..<10)
        #expect(layout.locate(4)?.offset == 4)
        #expect(layout.locate(11) == nil)
        #expect(layout.position(fragment: 2, offset: 1) == 1)
        #expect(layout.position(fragment: 3, offset: 0) == nil)
    }

    @Test func scansTagsQuotesAndComments() {
        let html = Array(#"<p title="a > b">x</p><!-- <img> --><br/>< 3 <img src='y'>"#.utf8)
        var names: [String] = []
        HTMLScanner.forEachTag(in: html, range: 0..<html.count) { range in
            names.append(String(decoding: HTMLScanner.name(ofTagAt: range, in: html), as: UTF8.self))
        }
        #expect(names == ["p", "/p", "", "br", "img"])
        // An offset inside a tag moves before it; one inside a UTF-8 character before that.
        let text = Array("<p>汉字</p>".utf8)
        #expect(HTMLScanner.insertionPoint(in: text, at: 1, within: 0..<text.count, encoding: .utf8) == 0)
        #expect(HTMLScanner.insertionPoint(in: text, at: 4, within: 0..<text.count, encoding: .utf8) == 3)
        #expect(HTMLScanner.insertionPoint(in: Array("a &amp; b".utf8), at: 4, within: 0..<9, encoding: .utf8) == 2)
        // Windows-1252 has no sequences ("<p>" and a left double quote), and damaged UTF-8
        // (a stray continuation byte) is not stepped back over into the tag before it.
        #expect(HTMLScanner.insertionPoint(in: [0x3C, 0x70, 0x3E, 0x93, 0x41], at: 3, within: 0..<5, encoding: .windows1252) == 3)
        #expect(HTMLScanner.insertionPoint(in: [0x3C, 0x70, 0x3E, 0x93, 0x41], at: 3, within: 0..<5, encoding: .utf8) == 3)
        #expect(HTMLScanner.plainText(Array("<b>A</b> &amp; &#x4E2D;&#25991; &bogus;".utf8)[...], encoding: .utf8) == "A & 中文 &bogus;")
    }
}
