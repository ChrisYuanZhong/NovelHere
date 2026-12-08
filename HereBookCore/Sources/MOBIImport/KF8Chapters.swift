import CoreModel
import Foundation

/// Where a KF8 guide entry (the guide index: a type such as "toc" or "text", and a place)
/// points, in the reassembled flow.
struct GuideReference: Sendable, Equatable {
    var type: String
    var position: Int
}

/// A KF8 book's text as chapters: one per reassembled part (`KF8Layout`), with an anchor
/// element put wherever a table of contents entry points. The table of contents comes from
/// the NCX index, else from the `kindle:pos` links of the page the guide calls the table of
/// contents.
final class KF8Chapters: ChapterDocuments {
    let count: Int
    let toc: [PendingTOCEntry]
    let tocByChapter: [Int: [PendingTOCEntry]]
    let declaredTypes: [Int: Set<String>]
    private let text: [UInt8]
    private let flows: [Range<Int>]
    private let layout: KF8Layout
    private let encoding: MOBITextEncoding
    /// Per part: the anchors to put in, at offsets of the reassembled part.
    private let anchors: [Int: [(offset: Int, id: String)]]

    static let anchorPrefix = "kf8-pos-"

    /// - Parameter flows: the FDST's flows; empty when the book has none, which makes the
    ///   whole text the first flow.
    init(
        text: [UInt8], flows declaredFlows: [Range<Int>], layout: KF8Layout, ncx: [NCXEntry], guide: [GuideReference],
        encoding: MOBITextEncoding
    ) {
        self.text = text
        let clamped = declaredFlows.map { min($0.lowerBound, text.count)..<min($0.upperBound, text.count) }
        let flows = clamped.isEmpty ? [0..<text.count] : clamped
        self.flows = flows
        self.layout = layout
        self.encoding = encoding
        count = layout.parts.count

        var targets: [(title: String, level: Int, position: Int)] = ncx.compactMap { entry in
            Self.position(of: entry, in: layout).map { (entry.title, entry.level, $0) }
        }
        if targets.isEmpty, let page = guide.first(where: { $0.type == "toc" }), let place = layout.locate(page.position) {
            let page = layout.assemble(place.part, from: text[flows[0]])
            targets = Self.links(in: page, from: place.offset, layout: layout, encoding: encoding)
        }

        var anchors: [Int: [(offset: Int, id: String)]] = [:]
        var entries: [PendingTOCEntry] = []
        var placed = Set<Int>()
        for target in targets {
            guard let place = layout.locate(target.position) else { continue }
            let id = Self.anchorPrefix + String(target.position)
            if placed.insert(target.position).inserted {
                anchors[place.part, default: []].append((place.offset, id))
            }
            entries.append(PendingTOCEntry(title: target.title, level: target.level, chapterIndex: place.part, anchor: id))
        }
        self.anchors = anchors
        toc = entries
        tocByChapter = Dictionary(grouping: entries, by: \.chapterIndex)

        var types: [Int: Set<String>] = [:]
        for reference in guide where !reference.type.isEmpty {
            if let place = layout.locate(reference.position) {
                types[place.part, default: []].insert(reference.type)
            }
        }
        declaredTypes = types
    }

    func document(at index: Int) -> Data {
        var bytes = layout.assemble(index, from: text[flows[0]])
        if let marks = anchors[index], !marks.isEmpty {
            let body = HTMLScanner.bodyContent(of: bytes)
            let points = marks
                .map { (point: HTMLScanner.insertionPoint(in: bytes, at: $0.offset, within: body, encoding: encoding), id: $0.id) }
                .sorted { $0.point < $1.point }
            var anchored: [UInt8] = []
            anchored.reserveCapacity(bytes.count + 32 * points.count)
            var cursor = 0
            for mark in points {
                anchored += bytes[cursor..<mark.point]
                anchored += HTMLScanner.anchorElement(id: mark.id)
                cursor = mark.point
            }
            anchored += bytes[cursor...]
            bytes = anchored
        }
        return encoding.utf8Data(bytes)
    }

    func documentSize(at index: Int) -> Int {
        layout.size(of: index, flowSize: flows[0].count)
    }

    func flow(_ number: Int) -> Data? {
        guard number >= 1, flows.indices.contains(number) else { return nil }
        return Data(text[flows[number]])
    }

    /// Where an NCX entry points. Its fragment and offset (tag 6) say it most precisely, and
    /// its position (tag 1) names the same place or the start of the element around it.
    /// Some books write a wrong fragment number for entries that open a part (the part's
    /// number, seen in an owner's book), so where the two fall in different parts the
    /// position wins.
    static func position(of entry: NCXEntry, in layout: KF8Layout) -> Int? {
        let precise = entry.fragment.flatMap { layout.position(fragment: $0.number, offset: $0.offset) }
        guard let stated = entry.position, let statedPart = layout.locate(stated)?.part else { return precise }
        guard let precise, layout.locate(precise)?.part == statedPart else { return stated }
        return precise
    }

    /// The `kindle:pos` links of a table of contents page from `offset` on, with their text.
    private static func links(
        in page: [UInt8], from offset: Int, layout: KF8Layout, encoding: MOBITextEncoding
    ) -> [(title: String, level: Int, position: Int)] {
        var result: [(title: String, level: Int, position: Int)] = []
        let start = min(max(offset, 0), page.count)
        HTMLScanner.forEachTag(in: page, range: start..<page.count) { range in
            guard result.count < NCXEntry.maxEntries, HTMLScanner.name(ofTagAt: range, in: page) == Array("a".utf8),
                  let href = HTMLScanner.attribute("href", ofTagAt: range, in: page),
                  let link = KindleLink.position(String(decoding: href, as: UTF8.self)),
                  let position = layout.position(fragment: link.fragment, offset: link.offset)
            else { return }
            let end = HTMLScanner.find("</a", in: page, from: range.upperBound, end: min(page.count, range.upperBound + 2048))
            let title = HTMLScanner.plainText(page[range.upperBound..<(end ?? range.upperBound)], encoding: encoding)
            if !title.isEmpty { result.append((title, 0, position)) }
        }
        return result
    }
}
