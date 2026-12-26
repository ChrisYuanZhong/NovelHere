import CoreModel
import Foundation

/// A flat bookmark list gives reliable destinations but may abbreviate the printed
/// titles. Only infer extra destinations from standalone rows within a numbered chapter.
enum ScanHeadings {
    private static let section = try! NSRegularExpression(
        pattern: #"^([0-9]{1,4}(?:[.．][0-9]{1,3}){1,3})[ ：:、]*([\p{Lo}\p{Lu}\p{Lt}][^。！？；，,;!?…]{0,60})$"#)
    private static let chapter = try! NSRegularExpression(pattern: #"^(?:第 *|(?i:chapter) +)([0-9]{1,4})(?: *章|\b)"#)

    static func path(_ text: String) -> [Int]? {
        guard text.first?.isNumber == true, text.utf16.count <= 80,
              let match = section.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text), text.last?.isNumber != true,
              !text.hasSuffix(".") else { return nil }
        return text[range].split(whereSeparator: { $0 == "." || $0 == "．" }).compactMap { Int($0) }
    }

    static func enrich(_ contents: inout PDFContents) {
        let grouped = Dictionary(grouping: contents.toc, by: \.chapterIndex)
        var result: [TOCEntry] = []
        for var entry in contents.toc {
            let index = entry.chapterIndex
            let span = contents.chapters[index].paragraphs
            guard !contents.chapters[index].isFrontMatter, entry.utf16Offset == 0, let first = span.first, contents.paragraphs[first].scannedHeading,
                  HeadingChapters.standard.kind(of: contents.paragraphs[first].text) != nil else {
                result.append(entry)
                continue
            }
            let printed = contents.paragraphs[first].text
            entry.title = printed
            contents.chapters[index].title = printed
            contents.chapters[index].ruleHeading = .init(paragraph: first, level: entry.level + 1)
            result.append(entry)
            guard grouped[index]?.count == 1,
                  let match = chapter.firstMatch(in: printed, range: NSRange(printed.startIndex..., in: printed)),
                  let range = Range(match.range(at: 1), in: printed), let number = Int(printed[range]) else { continue }
            var previous = [number]
            var offset = 0
            for i in span {
                let paragraph = contents.paragraphs[i]
                defer { offset += paragraph.length + 1 }
                guard paragraph.scannedHeading, let path = path(paragraph.text), path.first == number,
                      path.count <= previous.count + 1, path.dropLast().elementsEqual(previous.prefix(path.count - 1)),
                      previous.lexicographicallyPrecedes(path) else { continue }
                previous = path
                let level = entry.level + path.count - 1
                result.append(TOCEntry(title: paragraph.text, level: level, chapterIndex: index, utf16Offset: offset))
                contents.paragraphs[i].runs.append(.init(range: 0..<paragraph.length, kind: .heading(level: level + 1)))
            }
        }
        contents.toc = result
    }
}

extension PDFBook {
    /// Rebuild navigation for one immutable stored chapter, never reflowing its text.
    public static func detectedEntries(in text: String, chapterIndex: Int) -> [TOCEntry] {
        var offsets: [Int] = []
        var offset = 0
        let rows = text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            let length = line.utf16.count
            offsets.append(offset)
            offset += length + 1
            return PDFParagraph(text: String(line), runs: [], headingSize: nil, scannedHeading: true, length: length)
        }
        var contents = PDFAnalysis.headingContents(rows)
        ScanHeadings.enrich(&contents)
        return contents.toc.compactMap { entry in
            guard !entry.title.isEmpty else { return nil }
            let first = contents.chapters[entry.chapterIndex].paragraphs.lowerBound
            return TOCEntry(title: entry.title, level: entry.level, chapterIndex: chapterIndex,
                            utf16Offset: offsets[first] + entry.utf16Offset)
        }
    }
}
