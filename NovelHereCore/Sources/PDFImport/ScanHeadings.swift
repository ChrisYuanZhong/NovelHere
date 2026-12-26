import CoreModel
import Foundation

/// Insert linked subsections in reading order. Where the printed list leaves
/// gaps, infer additional destinations from standalone, ordered section numbers.
enum ScanHeadings {
    private static let section = try! NSRegularExpression(
        pattern: #"^([0-9]{1,4}(?: *[.．] *[0-9]{1,3}){1,3})[ ：:、]*([\p{Lo}\p{Lu}\p{Lt}][^。！？；，,;!?…]{0,60})$"#)
    private static let chapter = try! NSRegularExpression(pattern: #"^(?:第 *|(?i:chapter) +)([0-9]{1,4})(?: *章|\b)"#)

    static func path(_ text: String) -> [Int]? {
        guard text.first?.isNumber == true, text.utf16.count <= 80,
              let match = section.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text), text.last?.isNumber != true,
              !text.hasSuffix(".") else { return nil }
        return text[range].filter { !$0.isWhitespace }.split(whereSeparator: { $0 == "." || $0 == "．" }).compactMap { Int($0) }
    }

    static func enrich(_ contents: inout PDFContents) {
        let grouped = Dictionary(grouping: contents.toc, by: \.chapterIndex)
        var result: [TOCEntry] = []
        // Long chapters are cut into storage parts. Only the first part has
        // a TOC entry, but later parts can still contain linked subsections.
        var previous: [Int] = []
        var baseLevel = 0
        var levels: [[Int]: Int] = [:]
        for (index, stored) in contents.chapters.enumerated() {
            let span = stored.paragraphs
            if let entries = grouped[index] {
                result += entries
                previous = []
                levels.removeAll(keepingCapacity: true)
                guard entries.count == 1, let entry = entries.first, entry.utf16Offset == 0,
                      let first = span.first else { continue }
                baseLevel = entry.level
                let heading = contents.paragraphs[first]
                if heading.scannedHeading, HeadingChapters.standard.kind(of: heading.text) != nil,
                   let match = chapter.firstMatch(in: heading.text, range: NSRange(heading.text.startIndex..., in: heading.text)),
                   let range = Range(match.range(at: 1), in: heading.text), let number = Int(heading.text[range]) {
                    previous = [number]
                }
            }
            guard !stored.isFrontMatter else { continue }
            var offset = 0
            for i in span {
                let paragraph = contents.paragraphs[i]
                defer { offset += paragraph.length + 1 }
                let title: String
                var level: Int
                if case .heading(let label, let depth) = paragraph.printedLink, depth > 0 {
                    title = label
                    level = depth
                } else {
                    guard paragraph.printedLink == nil, paragraph.scannedHeading, !previous.isEmpty,
                          let path = path(paragraph.text), path.first == previous.first,
                          path.count <= previous.count + 1, path.dropLast().elementsEqual(previous.prefix(path.count - 1)),
                          previous.lexicographicallyPrecedes(path) else { continue }
                    title = paragraph.text
                    level = baseLevel + path.count - 1
                }
                // A parent missed in the printed list can still have been
                // recovered from the body. Use its actual navigation depth.
                if let path = path(title) {
                    if let parent = levels[Array(path.dropLast())] { level = parent + 1 }
                    levels[path] = level
                    previous = path
                }
                result.append(TOCEntry(title: title, level: level, chapterIndex: index, utf16Offset: offset))
                contents.paragraphs[i].runs.append(.init(range: 0..<paragraph.length, kind: .heading(level: level + 1)))
            }
        }
        contents.toc = result
    }
}

extension PDFBook {
    /// Rebuild navigation for one immutable stored chapter, never reflowing its text.
    public static func detectedEntries(in text: String, chapterIndex: Int) -> [TOCEntry] {
        var stored = StoredPDFContents()
        stored.append(text)
        return ((try? stored.detected()) ?? []).map { entry in
            var entry = entry
            entry.chapterIndex = chapterIndex
            return entry
        }
    }
}

extension PDFBook {
    /// Run detection on a common sequence, then map its virtual chapter offsets
    /// back to the immutable storage chapters (including a heading mid-chapter).
    static func remappedEntries(_ rows: [PDFParagraph], starts: [Int]) -> [TOCEntry] {
        guard !starts.isEmpty else { return [] }
        var offsets = [0]
        offsets.reserveCapacity(rows.count + 1)
        for (index, row) in rows.enumerated() { offsets.append(offsets[index] + row.length + 1) }
        var result = PDFAnalysis.headingContents(rows)
        ScanHeadings.enrich(&result)
        var index = 0
        return result.toc.compactMap { entry in
            guard !entry.title.isEmpty else { return nil }
            let first = result.chapters[entry.chapterIndex].paragraphs.lowerBound
            let absolute = offsets[first] + entry.utf16Offset
            while index + 1 < starts.count, offsets[starts[index + 1]] <= absolute { index += 1 }
            return TOCEntry(title: entry.title, level: entry.level, chapterIndex: index,
                            utf16Offset: absolute - offsets[starts[index]])
        }
    }
}

/// Older imports have no page geometry. Retain short paragraphs and exact
/// UTF-16 lengths only, including the paragraph breaks between stored chapters.
public struct StoredPDFContents: Sendable {
    private var paragraphs: [PDFParagraph] = []
    private var starts: [Int] = []
    public init() {}

    public mutating func append(_ text: String) {
        starts.append(paragraphs.count)
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let length = line.utf16.count
            paragraphs.append(PDFParagraph(text: length <= 2048 ? String(line) : "", runs: [],
                                           headingSize: nil, scannedHeading: true, length: length))
        }
    }

    public func detected(onlyLinked: Bool = false) throws -> [TOCEntry] {
        let links = try PrintedLinks.resolve(PrintedLinks.storedRows(paragraphs))
        if links.isEmpty && onlyLinked { return [] }
        var rows = paragraphs
        for (index, link) in links { rows[index].printedLink = link }
        return PDFBook.remappedEntries(rows, starts: starts)
    }
}
