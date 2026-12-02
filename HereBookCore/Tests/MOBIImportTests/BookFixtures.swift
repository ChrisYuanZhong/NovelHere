import Foundation
@testable import MOBIImport

/// One book's records (a MOBI 6 book, or a KF8 book or half): record numbers in its header
/// are relative to its first record.
struct SectionWriter {
    enum IndexKind { case ncx, skeleton, fragment, guide }

    var header = HeaderWriter()
    var text: [UInt8] = []
    var textOptions = TextRecordOptions()
    var indexes: [(kind: IndexKind, writer: IndexWriter)] = []
    var resources: [[UInt8]] = []
    /// KF8: the flows' (start, end).
    var flows: [Range<Int>]?
    /// Where the header says the first resource is, when not at `resources` (a combined
    /// file's KF8 half).
    var firstImageElsewhere = false

    func records() -> [[UInt8]] {
        var header = header
        var records: [[UInt8]] = [[]]
        let written = TextRecordWriter.records(for: text, options: textOptions)
        records += written.text
        header.textLength = text.count
        header.textRecordCount = written.text.count
        header.extraDataFlags = textOptions.extraDataFlags
        switch textOptions.compression {
        case .none: header.compression = 1
        case .palmDOC: header.compression = 2
        case .huffCDIC:
            header.compression = 17480
            header.huffRecord = records.count
            header.huffRecordCount = written.huff.count
            records += written.huff
        }
        for (kind, writer) in indexes {
            switch kind {
            case .ncx: header.ncxIndex = records.count
            case .skeleton: header.skeletonIndex = records.count
            case .fragment: header.fragmentIndex = records.count
            case .guide: header.guideIndex = records.count
            }
            records += writer.records()
        }
        if !resources.isEmpty {
            header.firstImage = records.count
            records += resources
        }
        if let flows {
            header.fdstRecord = records.count
            header.fdstCount = flows.count
            var fdst: [UInt8] = Array("FDST".utf8)
            fdst.appendUInt32(12)
            fdst.appendUInt32(flows.count)
            for flow in flows {
                fdst.appendUInt32(flow.lowerBound)
                fdst.appendUInt32(flow.upperBound)
            }
            if firstImageElsewhere { header.firstImage = records.count }
            records.append(fdst)
        }
        records.append(Array("FLIS".utf8) + [UInt8](repeating: 0, count: 32))
        records.append(Array("FCIS".utf8) + [UInt8](repeating: 0, count: 40))
        records[0] = header.record()
        return records
    }

    static let endOfFile: [UInt8] = [0xE9, 0x8E, 0x0D, 0x0A]

    /// A file of this book alone.
    func data(name: String = "Test_Book", typeCreator: String = "BOOKMOBI") -> Data {
        PalmDBWriter(name: name, typeCreator: typeCreator, records: records() + [Self.endOfFile]).data()
    }

    /// A combined file: this MOBI 6 book, a BOUNDARY record, then the KF8 half.
    /// - Parameter declaresBoundary: whether EXTH 121 says where the KF8 half starts.
    static func combined(mobi6: SectionWriter, kf8: SectionWriter, declaresBoundary: Bool = true) -> Data {
        var mobi6 = mobi6
        let first = mobi6.records()
        if declaresBoundary {
            mobi6.header.addEXTH(EXTHRecords.kf8Boundary, integer: first.count + 1)
        }
        let records = mobi6.records() + [Array("BOUNDARY".utf8)] + kf8.records() + [endOfFile]
        return PalmDBWriter(records: records).data()
    }
}

/// The table of contents of a fixture: an entry per place, a level, and the entry it is
/// under.
struct FixtureTOCEntry {
    var title: String
    var place: String
    var depth = 0
    var parent: Int?
}

/// The MOBI 6 test book: a cover page, a contents page, two chapters (the first long enough
/// to span records, with CJK characters cut by record boundaries), an empty stretch between
/// page breaks, and a table of contents entry in the middle of a chapter.
enum MOBI6Fixture {
    static let longParagraph = String(repeating: "汉字测试，这是第一章的正文。Plain words too. ", count: 300)

    static let template = """
        <html><head><guide><reference type="toc" title="Table of Contents" filepos=[[toc]] /></guide></head><body>\
        <p><img recindex="00001" alt="Cover"></p><mbp:pagebreak/>\
        {{toc}}<h1>Contents</h1>\
        <p><a filepos=[[one]]>Chapter One</a></p><p><a filepos=[[two]]>Chapter Two</a></p>\
        <p><a filepos=[[twoB]]>Part B</a></p><mbp:pagebreak/>\
        {{one}}<h1>Chapter One</h1>\
        <p>The first chapter has <b>bold</b> and <i>italic</i> words, &amp; an ümlaut.</p>\
        <p><img recindex="00002"></p>\
        <p>\(longParagraph)</p><MBP:PAGEBREAK />\
        <p> </p><mbp:pagebreak></mbp:pagebreak>\
        {{two}}<h2>Chapter Two</h2>\
        <p>Second chapter, first part.</p>\
        <p>{{twoB}}Part B starts here.</p>\
        </body></html>
        """

    static let toc = [
        FixtureTOCEntry(title: "Contents", place: "toc"),
        FixtureTOCEntry(title: "Chapter One", place: "one"),
        FixtureTOCEntry(title: "Chapter Two", place: "two"),
        FixtureTOCEntry(title: "Part B", place: "twoB", depth: 1, parent: 2),
    ]

    static let images = [FixtureImages.png(), FixtureImages.jpeg()]

    /// - Parameters:
    ///   - withNCX: false leaves the NCX index out (the contents page, then the headings,
    ///     give the table of contents).
    ///   - template: the HTML, with `{{place}}` and `[[place]]` (a `filepos`).
    static func section(
        template: String = template, toc: [FixtureTOCEntry] = toc, withNCX: Bool = true,
        options: TextRecordOptions = TextRecordOptions(), encoding: Int = 65001,
        encode: (String) -> [UInt8] = { Array($0.utf8) }
    ) -> SectionWriter {
        var html = MarkedHTML(template, encode: encode)
        let places = html.places
        html.fill { String(format: "%010d", places[$0] ?? 0) }

        var section = SectionWriter()
        section.text = html.bytes
        section.textOptions = options
        section.header.encoding = encoding
        section.header.version = 6
        section.header.mobiHeaderLength = 232
        section.header.fullName = "Fixture Full Name"
        section.header.addEXTH(EXTHRecords.author, "First Author")
        section.header.addEXTH(EXTHRecords.author, "Second Author")
        section.header.addEXTH(EXTHRecords.updatedTitle, "Fixture Title")
        section.header.addEXTH(EXTHRecords.isbn, "978-0-00-000000-0")
        section.header.addEXTH(EXTHRecords.coverOffset, integer: 0)
        section.header.addEXTH(EXTHRecords.thumbnailOffset, integer: 1)
        if withNCX {
            var ncx = IndexWriter(tags: IndexWriter.ncxTags.filter { $0.tag != 6 })
            for (number, entry) in toc.enumerated() {
                var values: [Int: [Int]] = [1: [places[entry.place] ?? 0], 2: [100], 3: [ncx.cncxOffset(of: entry.title)], 4: [entry.depth]]
                if let parent = entry.parent { values[21] = [parent] }
                ncx.add(name: String(format: "%02X", number), values)
            }
            section.indexes.append((.ncx, ncx))
        }
        section.resources = images + [Array("RESC".utf8) + [UInt8](repeating: 0, count: 16)]
        return section
    }
}

/// The KF8 test book: a cover part, a contents part of `kindle:pos` links, two chapters
/// (the first long and with an image), a stylesheet flow; every part's body cut into small
/// fragments.
enum KF8Fixture {
    static let css = "h1 { text-align: center; color: #336699 }"

    static let parts = [
        #"<div><img src="kindle:embed:0001?mime=image/png" alt="Cover"/></div>"#,
        """
        {{toc}}<h1>Contents</h1>\
        <p><a href="kindle:pos:fid:[[fid-one]]:off:[[off-one]]">Chapter One</a></p>\
        <p><a href="kindle:pos:fid:[[fid-two]]:off:[[off-two]]">Chapter Two</a></p>\
        <p><a href="kindle:pos:fid:[[fid-twoB]]:off:[[off-twoB]]">Part B</a></p>
        """,
        """
        <h1 id="c1">{{one}}Chapter One</h1>\
        <p>The first chapter has <b>bold</b> and <em>emphasis</em>.</p>\
        <p><img src="kindle:embed:0002?mime=image/jpeg"/></p>\
        <p>\(MOBI6Fixture.longParagraph)</p>
        """,
        """
        <h2>{{two}}Chapter Two</h2><p>Second chapter, first part.</p>\
        <p>{{twoB}}Part B starts here.</p>
        """,
    ]

    static let toc = MOBI6Fixture.toc

    static func head(title: String) -> String {
        """
        <?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head>\
        <title>\(title)</title><link href="kindle:flow:0001?mime=text/css" rel="stylesheet" type="text/css"/>\
        </head><body aid="0">
        """
    }

    static let tail = "</body></html>"

    struct Layout {
        var flow: [UInt8] = []
        var places: [String: Int] = [:]
        /// Per fragment: insert position, part, offset after the skeleton, length.
        var fragments: [(position: Int, part: Int, offset: Int, length: Int)] = []
        var skeletons: [(start: Int, length: Int, count: Int)] = []

        /// The fragment a position is in, and the offset into it.
        func fragment(at position: Int) -> (number: Int, offset: Int) {
            let number = fragments.lastIndex { $0.position <= position } ?? 0
            return (number, position - fragments[number].position)
        }
    }

    static func layout(parts: [String], fragmentSize: Int) -> Layout {
        func lay(_ bodies: [[UInt8]]) -> Layout {
            var layout = Layout()
            for (number, body) in bodies.enumerated() {
                let skeleton = Array(head(title: "Part \(number)").utf8) + Array(tail.utf8)
                let insert = Array(head(title: "Part \(number)").utf8).count
                let start = layout.flow.count
                layout.flow += skeleton
                var offset = 0
                var count = 0
                while offset < body.count {
                    let length = min(fragmentSize, body.count - offset)
                    layout.fragments.append((start + insert + offset, number, offset, length))
                    layout.flow += body[offset..<(offset + length)]
                    offset += length
                    count += 1
                }
                layout.skeletons.append((start, skeleton.count, count))
            }
            return layout
        }
        // Places first, with the references unwritten (they keep their length), then the
        // references written from them.
        let marked = parts.map { MarkedHTML($0) }
        var layout = lay(marked.map(\.bytes))
        var places: [String: Int] = [:]
        for (number, html) in marked.enumerated() {
            let base = layout.skeletons[number].start + Array(head(title: "Part \(number)").utf8).count
            for (name, offset) in html.places { places[name] = base + offset }
        }
        let first = layout
        let filled = marked.map { html -> [UInt8] in
            var html = html
            html.fill { name in
                let place = places[String(name.dropFirst(4))] ?? 0
                let fragment = first.fragment(at: place)
                return base32(name.hasPrefix("fid-") ? fragment.number : fragment.offset, width: 10)
            }
            return html.bytes
        }
        layout = lay(filled)
        layout.places = places
        return layout
    }

    static func base32(_ value: Int, width: Int) -> String {
        let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUV")
        var result = ""
        var rest = value
        repeat {
            result.insert(digits[rest % 32], at: result.startIndex)
            rest /= 32
        } while rest > 0
        return String(repeating: "0", count: max(0, width - result.count)) + result
    }

    /// - Parameters:
    ///   - css: the stylesheet flow every part links.
    ///   - withNCX: false leaves the NCX out (the guide's contents page gives the table of
    ///     contents).
    static func section(
        parts: [String] = parts, css: String = css, toc: [FixtureTOCEntry] = toc, fragmentSize: Int = 48,
        withNCX: Bool = true, withGuide: Bool = true, options: TextRecordOptions = TextRecordOptions(),
        images: [[UInt8]] = MOBI6Fixture.images
    ) -> SectionWriter {
        let layout = layout(parts: parts, fragmentSize: fragmentSize)
        var section = SectionWriter()
        section.text = layout.flow + Array(css.utf8)
        section.flows = [0..<layout.flow.count, layout.flow.count..<(layout.flow.count + css.utf8.count)]
        section.textOptions = options
        section.header.version = 8
        section.header.fullName = "KF8 Fixture"
        section.header.addEXTH(EXTHRecords.author, "KF8 Author")
        section.header.addEXTH(EXTHRecords.language, "zh-CN")
        section.header.addEXTH(EXTHRecords.asin, "B000FIXTURE")
        section.header.addEXTH(EXTHRecords.coverOffset, integer: 0)

        var fragments = IndexWriter(tags: IndexWriter.fragmentTags)
        let selector = fragments.cncxOffset(of: "P-//*[@aid='0']")
        var sequence = 0
        for fragment in layout.fragments {
            fragments.add(
                name: String(format: "%010d", fragment.position),
                [2: [selector], 3: [fragment.part], 4: [sequence], 6: [fragment.offset, fragment.length]])
            sequence += 1
        }
        var skeletons = IndexWriter(tags: IndexWriter.skeletonTags)
        for (number, skeleton) in layout.skeletons.enumerated() {
            skeletons.add(
                name: String(format: "SKEL%010d", number),
                [1: [skeleton.count, skeleton.count], 6: [skeleton.start, skeleton.length, skeleton.start, skeleton.length]])
        }
        section.indexes = [(.fragment, fragments), (.skeleton, skeletons)]
        if withGuide, let tocPlace = layout.places["toc"] {
            var guide = IndexWriter(tags: IndexWriter.guideTags)
            let place = layout.fragment(at: tocPlace)
            guide.add(name: "toc", [1: [guide.cncxOffset(of: "Contents")], 6: [place.number, place.offset]])
            section.indexes.append((.guide, guide))
        }
        if withNCX {
            var ncx = IndexWriter(tags: IndexWriter.ncxTags)
            for (number, entry) in toc.enumerated() {
                let position = layout.places[entry.place] ?? 0
                let place = layout.fragment(at: position)
                var values: [Int: [Int]] = [
                    1: [position], 2: [10], 3: [ncx.cncxOffset(of: entry.title)], 4: [entry.depth],
                    6: [place.number, place.offset],
                ]
                if let parent = entry.parent { values[21] = [parent] }
                ncx.add(name: String(format: "%03X", number), values)
            }
            section.indexes.append((.ncx, ncx))
        }
        section.resources = images
        return section
    }
}
