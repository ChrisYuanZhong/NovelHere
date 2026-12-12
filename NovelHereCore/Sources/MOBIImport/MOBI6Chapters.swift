import CoreModel
import Foundation

/// A MOBI 6 book's text as chapters.
///
/// The text is one HTML stream: a `<head>` holding the guide, then the body, with
/// `<mbp:pagebreak/>` between chapters. Links and the guide point at byte offsets of the
/// stream (`filepos`), and images name their record (`recindex`, from the first image
/// record). So, before anything is parsed:
///
/// - the body is cut at its page breaks, and a stretch with no text and no image is joined
///   to the chapter after it (a book without page breaks is cut where its table of
///   contents points instead);
/// - an anchor element is put at the offset of every table of contents entry, moved out of
///   any tag it falls in (and past a page break it falls on, into the chapter it opens);
/// - every `<img recindex="N">` becomes `<img src="mobi-recindex:N">`, which the book
///   resolves to a resource name.
///
/// The changes are kept as a list of edits by offset and applied as each chapter's document
/// is made, so the text is held once.
final class MOBI6Chapters: ChapterDocuments {
    struct Edit: Sendable {
        var range: Range<Int>
        var replacement: [UInt8]
    }

    let count: Int
    let toc: [PendingTOCEntry]
    let tocByChapter: [Int: [PendingTOCEntry]]
    let declaredTypes: [Int: Set<String>]
    private let text: [UInt8]
    private let encoding: MOBITextEncoding
    /// The ranges of `text` each chapter is made of, in order.
    private let chapterRanges: [[Range<Int>]]
    /// Sorted by start, an insertion before a replacement at the same offset; none overlap.
    private let edits: [Edit]

    static let documentPrefix = Array(
        #"<html><head><meta http-equiv="Content-Type" content="text/html; charset=utf-8"/></head><body>"#.utf8)
    static let documentSuffix = Array("</body></html>".utf8)
    static let anchorPrefix = "mobi-filepos-"
    /// The longest link label read from a table of contents page.
    static let maxLabelBytes = 2048
    /// In a book without page breaks, the most bytes between two links of its contents page
    /// (from tag to tag): a contents page's links are a line apart, while the text after it
    /// has paragraphs between its links.
    static let maxContentsLinkGap = 4096

    private struct Scan {
        var bodyStart: Int?
        var bodyEnd: Int?
        var breaks: [Range<Int>] = []
        var edits: [Edit] = []
        /// Where the rewritten images are, in order.
        var images: [Int] = []
        var links: [(tag: Range<Int>, target: Int)] = []
        var guide: [(type: String, target: Int)] = []
    }

    init(text: [UInt8], encoding: MOBITextEncoding, ncx: [NCXEntry]) {
        self.text = text
        self.encoding = encoding
        var scan = Self.scan(text)
        let start = min(scan.bodyStart ?? 0, text.count)
        let end = scan.bodyEnd.map { $0 >= start ? $0 : text.count } ?? text.count
        let body = start..<end

        // What the table of contents points at: the NCX index, else the links on the page
        // the guide calls the table of contents.
        var targets: [(title: String, level: Int, position: Int)] = ncx.compactMap { entry in
            entry.position.map { (entry.title, entry.level, $0) }
        }
        var breaks = scan.breaks.filter { body.contains($0.lowerBound) }
        if targets.isEmpty, let toc = scan.guide.first(where: { $0.type == "toc" }) {
            var tocStart = min(max(toc.target, start), end)
            // A target on the page break that opens the contents page means the page after it.
            if let onBreak = breaks.first(where: { $0.lowerBound <= tocStart && tocStart < $0.upperBound }) {
                tocStart = onBreak.upperBound
            }
            let pageEnd = breaks.first { $0.lowerBound >= tocStart }?.lowerBound
            let tocEnd = pageEnd ?? end
            var previousLink: Int?
            for link in scan.links where (tocStart..<tocEnd).contains(link.tag.lowerBound) && targets.count < NCXEntry.maxEntries {
                // No page break ends the contents page: it ends at the first link far from
                // the one before it, so the links of the text after it (a note's way back,
                // a cross-reference) do not become chapters.
                if pageEnd == nil, let previousLink, link.tag.lowerBound - previousLink > Self.maxContentsLinkGap { break }
                previousLink = link.tag.lowerBound
                let title = Self.label(after: link.tag, in: text, encoding: encoding)
                if !title.isEmpty { targets.append((title, 0, link.target)) }
            }
        }

        /// Where an anchor for `position` goes: out of tags, and past a page break it is on.
        let pageBreaks = breaks
        let pageBreakStarts = breaks.map(\.lowerBound)
        func insertionPoint(_ position: Int) -> Int {
            let point = HTMLScanner.insertionPoint(in: text, at: position, within: body, encoding: encoding)
            let next = Self.firstIndex(in: pageBreakStarts, atOrAfter: point)
            return next < pageBreaks.count && pageBreaks[next].lowerBound == point ? pageBreaks[next].upperBound : point
        }

        // Without page breaks, chapters start where the table of contents points.
        if breaks.isEmpty {
            let points = Set(targets.map { insertionPoint($0.position) }).filter { $0 > start && $0 < end }
            breaks = points.sorted().map { $0..<$0 }
        }
        var pieces: [Range<Int>] = []
        var pieceStart = start
        for pageBreak in breaks where pageBreak.lowerBound >= pieceStart {
            pieces.append(pieceStart..<pageBreak.lowerBound)
            pieceStart = pageBreak.upperBound
        }
        pieces.append(pieceStart..<max(pieceStart, end))

        var anchorIDs: [Int: String] = [:]
        for target in targets where anchorIDs[target.position] == nil {
            let id = Self.anchorPrefix + String(target.position)
            anchorIDs[target.position] = id
            let point = insertionPoint(target.position)
            scan.edits.append(Edit(range: point..<point, replacement: HTMLScanner.anchorElement(id: id)))
        }
        edits = scan.edits.sorted { a, b in
            a.range.lowerBound != b.range.lowerBound ? a.range.lowerBound < b.range.lowerBound : a.range.isEmpty && !b.range.isEmpty
        }

        // Stretches with nothing to show join the chapter after them.
        var chapters: [[Range<Int>]] = []
        var chapterOfPiece: [Int] = []
        var pending: [Range<Int>] = []
        for piece in pieces {
            pending.append(piece)
            chapterOfPiece.append(chapters.count)
            if Self.hasVisibleContent(text, in: piece, images: scan.images) {
                chapters.append(pending)
                pending = []
            }
        }
        if !pending.isEmpty {
            if chapters.isEmpty {
                chapters.append(pending)
            } else {
                chapters[chapters.count - 1] += pending
                for index in chapterOfPiece.indices where chapterOfPiece[index] == chapters.count {
                    chapterOfPiece[index] = chapters.count - 1
                }
            }
        }
        chapterRanges = chapters
        count = chapters.count

        func chapter(at point: Int) -> Int {
            // The last piece that starts at or before the point.
            var low = 0
            var high = pieces.count - 1
            while low < high {
                let middle = (low + high + 1) / 2
                if pieces[middle].lowerBound <= point { low = middle } else { high = middle - 1 }
            }
            return chapterOfPiece[low]
        }
        toc = targets.map { target in
            PendingTOCEntry(
                title: target.title, level: target.level, chapterIndex: chapter(at: insertionPoint(target.position)),
                anchor: anchorIDs[target.position])
        }
        tocByChapter = Dictionary(grouping: toc, by: \.chapterIndex)
        var types: [Int: Set<String>] = [:]
        for reference in scan.guide where !reference.type.isEmpty {
            types[chapter(at: insertionPoint(reference.target)), default: []].insert(reference.type)
        }
        declaredTypes = types
    }

    func document(at index: Int) -> Data {
        var bytes = Self.documentPrefix
        let ranges = chapterRanges[index]
        for (number, range) in ranges.enumerated() {
            // An anchor at the very end of the body belongs to the last chapter.
            let takesEnd = index == chapterRanges.count - 1 && number == ranges.count - 1
            var cursor = range.lowerBound
            var next = firstEdit(atOrAfter: range.lowerBound)
            while next < edits.count {
                let edit = edits[next]
                guard edit.range.lowerBound < range.upperBound
                    || (takesEnd && edit.range.isEmpty && edit.range.lowerBound == range.upperBound)
                else { break }
                if edit.range.lowerBound >= cursor {
                    bytes += text[cursor..<edit.range.lowerBound]
                    bytes += edit.replacement
                    cursor = min(edit.range.upperBound, range.upperBound)
                }
                next += 1
            }
            if cursor < range.upperBound { bytes += text[cursor..<range.upperBound] }
        }
        bytes += Self.documentSuffix
        return encoding.utf8Data(bytes)
    }

    func documentSize(at index: Int) -> Int {
        Self.documentPrefix.count + chapterRanges[index].reduce(0) { $0 + $1.count } + Self.documentSuffix.count
    }

    func flow(_ number: Int) -> Data? { nil }

    private func firstEdit(atOrAfter offset: Int) -> Int {
        var low = 0
        var high = edits.count
        while low < high {
            let middle = (low + high) / 2
            if edits[middle].range.lowerBound < offset { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// The index of the first of the sorted `values` at or after `value`.
    private static func firstIndex(in values: [Int], atOrAfter value: Int) -> Int {
        var low = 0
        var high = values.count
        while low < high {
            let middle = (low + high) / 2
            if values[middle] < value { low = middle + 1 } else { high = middle }
        }
        return low
    }

    // MARK: Scanning

    private static func scan(_ text: [UInt8]) -> Scan {
        var scan = Scan()
        HTMLScanner.forEachTag(in: text, range: 0..<text.count) { range in
            let name = HTMLScanner.name(ofTagAt: range, in: text)
            switch String(decoding: name, as: UTF8.self) {
            case "body":
                if scan.bodyStart == nil { scan.bodyStart = range.upperBound }
            case "/body":
                scan.bodyEnd = range.lowerBound
            case "mbp:pagebreak":
                scan.breaks.append(range)
            case "/mbp:pagebreak":
                scan.edits.append(Edit(range: range, replacement: []))
            case "img":
                if let replacement = imageTag(at: range, in: text) {
                    scan.edits.append(Edit(range: range, replacement: replacement))
                    scan.images.append(range.lowerBound)
                }
            case "a":
                if let target = HTMLScanner.attribute("filepos", ofTagAt: range, in: text).flatMap(number) {
                    scan.links.append((range, target))
                }
            case "reference":
                if let target = HTMLScanner.attribute("filepos", ofTagAt: range, in: text).flatMap(number) {
                    let type = HTMLScanner.attribute("type", ofTagAt: range, in: text)
                        .map { String(decoding: $0, as: UTF8.self).lowercased() } ?? ""
                    scan.guide.append((type, target))
                }
            default:
                break
            }
        }
        return scan
    }

    /// `<img src="mobi-recindex:N" alt="…"/>` for an image that names its record; nil for
    /// one that does not (it is left as it is).
    private static func imageTag(at range: Range<Int>, in text: [UInt8]) -> [UInt8]? {
        let attributes = HTMLScanner.attributes(ofTagAt: range, in: text)
        func value(_ name: String) -> ArraySlice<UInt8>? {
            attributes.first { $0.name == Array(name.utf8) }?.value
        }
        guard let record = (value("recindex") ?? value("hirecindex") ?? value("lorecindex")).flatMap(number) else {
            return nil
        }
        var tag = Array("<img src=\"\(MOBIResourceName.recordIndexScheme)\(record)\"".utf8)
        if let alt = value("alt") {
            tag += Array(" alt=\"".utf8)
            for byte in alt {
                switch byte {
                case UInt8(ascii: "\""): tag += Array("&quot;".utf8)
                case UInt8(ascii: "<"): tag += Array("&lt;".utf8)
                default: tag.append(byte)
                }
            }
            tag.append(UInt8(ascii: "\""))
        }
        return tag + Array("/>".utf8)
    }

    /// The leading decimal digits of an attribute value (`filepos=0000012345`,
    /// `recindex="00001"`).
    private static func number(_ value: ArraySlice<UInt8>) -> Int? {
        let digits = value.drop { HTMLScanner.isSpace($0) }.prefix { (0x30...0x39).contains($0) }
        guard !digits.isEmpty, digits.count <= 12 else { return nil }
        return digits.reduce(0) { $0 * 10 + Int($1 - 0x30) }
    }

    /// The text of a link: what follows its tag up to `</a`.
    private static func label(after tag: Range<Int>, in text: [UInt8], encoding: MOBITextEncoding) -> String {
        let limit = min(text.count, tag.upperBound + maxLabelBytes)
        let end = HTMLScanner.find("</a", in: text, from: tag.upperBound, end: limit) ?? tag.upperBound
        return HTMLScanner.plainText(text[tag.upperBound..<end], encoding: encoding)
    }

    /// Whether a stretch has text outside its tags, or an image (`images`: the sorted
    /// offsets of the images).
    private static func hasVisibleContent(_ text: [UInt8], in range: Range<Int>, images: [Int]) -> Bool {
        var inTag = false
        for byte in text[range] {
            switch byte {
            case UInt8(ascii: "<"): inTag = true
            case UInt8(ascii: ">"): inTag = false
            default: if !inTag, !HTMLScanner.isSpace(byte) { return true }
            }
        }
        let next = firstIndex(in: images, atOrAfter: range.lowerBound)
        return next < images.count && images[next] < range.upperBound
    }
}
