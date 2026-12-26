import CoreModel
import Foundation
import TXTImport

/// A PDF's text as the book's chapters: what `PDFAnalysis` makes of the pages, kept by
/// `PDFBook` and turned into `ChapterContent` one chapter at a time.
struct PDFContents: Sendable {
    struct Chapter: Sendable, Equatable {
        var title: String
        /// Indices into `paragraphs`.
        var paragraphs: Range<Int>
        /// The paragraph a TXT chapter rule found, made a heading of this level unless its
        /// size already made it one.
        var ruleHeading: RuleHeading?
        var isFrontMatter: Bool

        init(title: String, paragraphs: Range<Int>, ruleHeading: RuleHeading? = nil, isFrontMatter: Bool) {
            self.title = title
            self.paragraphs = paragraphs
            self.ruleHeading = ruleHeading
            self.isFrontMatter = isFrontMatter
        }
    }

    struct RuleHeading: Sendable, Equatable {
        var paragraph: Int
        var level: Int
    }

    var paragraphs: [PDFParagraph]
    /// Never empty: a PDF without text has one empty chapter.
    var chapters: [Chapter]
    var toc: [TOCEntry]
    /// Heading size (to the half point) -> level 1...6, largest first.
    var headingLevels: [Double: Int]
    /// Pages with no text once running heads, footers and page numbers are gone.
    var usesBookmarks = false
    var linkedContents: [TOCEntry]?
    var textlessPages = IndexSet()
    var textlessPageRatio: Double

    func chapter(at index: Int) throws -> ChapterContent {
        guard chapters.indices.contains(index) else { throw BookImportError.chapterOutOfRange(index) }
        let chapter = chapters[index]
        var builder = ChapterTextBuilder()
        for paragraphIndex in chapter.paragraphs where paragraphs.indices.contains(paragraphIndex) {
            let paragraph = paragraphs[paragraphIndex]
            builder.breakParagraph()
            let start = builder.rawLength
            builder.append(paragraph.text)
            for run in paragraph.runs {
                builder.addRun(run.kind, range: start + run.range.lowerBound..<start + run.range.upperBound)
            }
            if let size = paragraph.headingSize, let level = headingLevels[size] {
                builder.addRun(.heading(level: level), from: start)
            } else if let heading = chapter.ruleHeading, heading.paragraph == paragraphIndex {
                builder.addRun(.heading(level: heading.level), from: start)
            }
        }
        let built = builder.finish()
        return ChapterContent(
            title: chapter.title, text: built.text, styleRuns: built.styleRuns, isFrontMatter: chapter.isFrontMatter)
    }

    /// UTF-16 offset in a chapter's text of a paragraph of it, plus `offset` into that
    /// paragraph: paragraphs are normalized already and joined by "\n".
    func offset(in chapter: Chapter, paragraph: Int, offset: Int) -> Int {
        let lower = chapter.paragraphs.lowerBound
        let upper = min(max(paragraph, lower), chapter.paragraphs.upperBound)
        return paragraphs[lower..<upper].reduce(0) { $0 + $1.length + 1 } + offset
    }
}

/// From the pages' lines to chapters (decision 71): running heads, footers and page
/// numbers dropped, the body's size and color found, each page's columns and line spacing
/// measured, lines joined into paragraphs, and chapters taken from the outline or, without
/// one, from TXT's chapter rules. An outline that does not divide the text is passed over
/// for the rules: one with a single chapter (a "Cover" bookmark alone), or one with a
/// chapter holding more than `outlineMaxShare` of the text (bookmarks for the front matter
/// only) where the rules find more chapters.
enum PDFAnalysis {
    /// An untitled stretch before the first bookmark this short is front matter (a title
    /// page, copyright and contents pages): listening may skip it. Longer than TXT's 1,000
    /// UTF-16 units, as a PDF's opening pages carry more than a TXT file's.
    static let leadingFrontMatterMaxLength = 5_000
    /// A destination this far above a line still points at it (the top of a heading's box
    /// and the top of the view differ by the line's leading).
    static let destinationSlack = 4.0
    /// An outline chapter holding more than this share of the text leaves it undivided.
    static let outlineMaxShare = 0.9

    /// - Throws: `CancellationError` when the task is canceled (checked between the steps
    ///   and page by page while lines are joined).
    static func analyze(pages rawPages: [PDFPageText], outline: [OutlineEntry]) throws -> PDFContents {
        let firstProfile = BodyProfile(pages: rawPages)
        let furniture = PageFurniture.furniture(in: rawPages, bodySize: firstProfile.size)
        var pages = rawPages
        for index in pages.indices where !furniture[index].isEmpty {
            pages[index].lines = pages[index].lines.enumerated().filter { !furniture[index].contains($0.offset) }.map(\.element)
        }
        let links = try PrintedLinks.analyze(&pages)
        let profile = BodyProfile(pages: pages)
        try Task.checkCancellation()

        let measured = pages.map { PageLayout.measure($0.lines, pageWidth: $0.width, bodySize: profile.size) }
        let bodyLineCounts = pages.map { page in
            page.lines.filter { profile.size <= 0 || abs($0.size - profile.size) <= profile.size * PageLayout.bodySizeTolerance }.count
        }
        let book = BookLayout(measured: measured, lineCounts: bodyLineCounts)
        let layouts = zip(pages, measured).map { book.layout(for: $0, measured: $1, bodySize: profile.size) }

        try Task.checkCancellation()
        let lineTexts = pages.flatMap { $0.lines.map(\.text) }
        let vocabulary = try Dehyphenator.vocabulary(of: lineTexts)
        let reflow = Reflow(
            profile: profile, dehyphenator: Dehyphenator(bookWords: vocabulary.words, bookCompounds: vocabulary.compounds),
            printedLinks: links)
        // Over every page: a PDF of more than `PDFBook.maxPages` pages is refused (`.tooLong`).
        let textless = pages.filter(\.lines.isEmpty).count
        let textlessRatio = pages.isEmpty ? 1 : Double(textless) / Double(pages.count)

        var contents: PDFContents
        let outlined = outline.isEmpty ? nil : try outlineContents(outline, pages: pages, layouts: layouts, reflow: reflow)
        if let outlined, hasDistinctTargets(outlined.toc) {
            contents = outlined
            // Two front-matter links can leave practically the entire book in one
            // chapter. Only replace such an outline when we found better coverage.
            if largestShare(of: outlined) > outlineMaxShare {
                let detected = headingContents(try reflow.run(pages: pages, layouts: layouts).paragraphs)
                if detected.chapters.filter({ $0.ruleHeading != nil }).count > outlined.toc.count,
                   largestShare(of: detected) < largestShare(of: outlined) {
                    contents = detected
                }
            }
        } else {
            contents = headingContents(try reflow.run(pages: pages, layouts: layouts).paragraphs)
        }
        if contents.usesBookmarks {
            if !reflow.printedLinks.isEmpty {
                contents.linkedContents = PDFBook.remappedEntries(contents.paragraphs, starts: contents.chapters.map { $0.paragraphs.lowerBound })
            }
        } else if !reflow.printedLinks.isEmpty || pages.contains(where: \.recognized) {
            ScanHeadings.enrich(&contents)
        }
        contents.textlessPages = IndexSet(pages.lazy.filter(\.lines.isEmpty).map(\.index))
        contents.textlessPageRatio = textlessRatio
        let sizes = Set(contents.paragraphs.compactMap(\.headingSize)).sorted(by: >)
        contents.headingLevels = Dictionary(uniqueKeysWithValues: sizes.enumerated().map { ($1, min($0 + 1, 6)) })
        if contents.chapters.isEmpty {
            contents.chapters = [PDFContents.Chapter(title: "", paragraphs: 0..<contents.paragraphs.count, isFrontMatter: false)]
        }
        return contents
    }

    static func hasDistinctTargets(_ entries: [TOCEntry]) -> Bool {
        guard let first = entries.first(where: { !$0.title.isEmpty }) else { return false }
        return entries.contains {
            !$0.title.isEmpty && ($0.chapterIndex != first.chapterIndex || $0.utf16Offset != first.utf16Offset)
        }
    }

    /// The share of the text (0...1) in the longest chapter.
    static func largestShare(of contents: PDFContents) -> Double {
        let lengths = contents.chapters.map { chapter in
            contents.paragraphs[chapter.paragraphs].reduce(0) { $0 + $1.length + 1 }
        }
        let total = lengths.reduce(0, +)
        return total > 0 ? Double(lengths.max() ?? 0) / Double(total) : 0
    }

    // MARK: Chapters from TXT's rules

    static func headingContents(_ paragraphs: [PDFParagraph]) -> PDFContents {
        let printed = PrintedContents(paragraphs)
        var paragraphs = paragraphs
        // Enrichment also examines the first paragraph of an untitled span.
        for index in printed.rows { paragraphs[index].scannedHeading = false }
        let spans = HeadingChapters.standard.spans(of: paragraphs, printed: printed)
        let chapters = spans.map { span in
            PDFContents.Chapter(
                title: span.title, paragraphs: span.start..<span.end,
                ruleHeading: span.headingParagraph.map { PDFContents.RuleHeading(paragraph: $0, level: span.level + 1) },
                isFrontMatter: span.isContentsList
                    || (span.title.isEmpty && span.partCount == 1 && spans.count > 1 && span.length <= ChapterCut.frontMatterMaxLength))
        }
        // One entry per heading, and one per untitled part so heading-less text stays
        // navigable; later parts of a long headed chapter get none (as TXT).
        let toc = spans.enumerated().compactMap { index, span -> TOCEntry? in
            guard span.part == 1 || span.title.isEmpty else { return nil }
            return TOCEntry(title: span.title, level: span.level, chapterIndex: index)
        }
        return PDFContents(paragraphs: paragraphs, chapters: chapters, toc: toc, headingLevels: [:], textlessPageRatio: 0)
    }

    // MARK: Chapters from the outline

    /// Top-level bookmarks start chapters, deeper ones are entries inside them; text before
    /// the first bookmark is an untitled leading chapter. An outline whose top level is one
    /// bookmark holding the rest (the book's title) is read from the level below.
    static func outlineContents(_ outline: [OutlineEntry], pages: [PDFPageText], layouts: [PageLayout], reflow: Reflow) throws -> PDFContents {
        // Each bookmark's line: the first line, in reading order, at or below its target;
        // on a page of columns, in the target's column when the bookmark says where it is.
        var firstOrdinal: [Int] = []
        var total = 0
        for page in pages {
            firstOrdinal.append(total)
            total += page.lines.count
        }
        let em = reflow.profile.size > 0 ? reflow.profile.size : 10
        let ordinals = outline.map { entry -> Int in
            guard entry.page >= 0, entry.page < pages.count else { return total }
            let lines = pages[entry.page].lines
            guard let top = entry.top else { return firstOrdinal[entry.page] }
            func atOrBelow(_ line: PDFTextLine) -> Bool { line.box.maxY <= top + destinationSlack }
            var index = lines.firstIndex(where: atOrBelow) ?? lines.count
            if let left = entry.left, entry.page < layouts.count, layouts[entry.page].columns.count > 1 {
                let layout = layouts[entry.page]
                let column = layout.column(of: PDFBox(x: left, y: top, width: 0, height: 0), em: em)
                let inColumn = lines.firstIndex { line in
                    atOrBelow(line) && layout.column(of: line.box, em: line.size > 0 ? line.size : em) == column
                }
                if let inColumn { index = inColumn }
            }
            return firstOrdinal[entry.page] + index
        }

        var chapterDepth = 0
        while chapterDepth < 3, outline.filter({ $0.depth == chapterDepth }).count == 1,
              outline.contains(where: { $0.depth > chapterDepth }) {
            chapterDepth += 1
        }
        var startOrdinals: [Int] = []
        var startTitles: [Int: String] = [:]
        for (entry, ordinal) in zip(outline, ordinals) where entry.depth == chapterDepth && ordinal < total {
            if startTitles[ordinal] == nil {
                startTitles[ordinal] = entry.title
                startOrdinals.append(ordinal)
            }
        }
        startOrdinals.sort()

        let result = try reflow.run(
            pages: pages, layouts: layouts, breaksBefore: Set(startOrdinals), targets: Set(ordinals.filter { $0 < total }))
        let paragraphs = result.paragraphs
        /// The first paragraph that starts at or after a line.
        func paragraph(atOrAfter ordinal: Int) -> Int {
            var low = 0
            var high = result.firstLines.count
            while low < high {
                let middle = (low + high) / 2
                if result.firstLines[middle] < ordinal { low = middle + 1 } else { high = middle }
            }
            return low
        }

        var chapters: [PDFContents.Chapter] = []
        var starts: [(paragraph: Int, title: String)] = []
        for ordinal in startOrdinals {
            let start = paragraph(atOrAfter: ordinal)
            guard start < paragraphs.count, starts.last?.paragraph != start else { continue }
            starts.append((start, startTitles[ordinal] ?? ""))
        }
        if let first = starts.first?.paragraph, first > 0 {
            let length = paragraphs[0..<first].reduce(0) { $0 + $1.length + 1 } - 1
            chapters.append(.init(title: "", paragraphs: 0..<first, isFrontMatter: length <= leadingFrontMatterMaxLength))
        } else if starts.isEmpty, !paragraphs.isEmpty {
            chapters.append(.init(title: "", paragraphs: 0..<paragraphs.count, isFrontMatter: false))
        }
        for (index, start) in starts.enumerated() {
            let end = index + 1 < starts.count ? starts[index + 1].paragraph : paragraphs.count
            chapters.append(.init(title: start.title, paragraphs: start.paragraph..<end, isFrontMatter: false))
        }

        var contents = PDFContents(paragraphs: paragraphs, chapters: chapters, toc: [], headingLevels: [:], textlessPageRatio: 0)
        /// The chapter holding a paragraph: the last that starts at or before it.
        func chapter(holding paragraph: Int) -> Int? {
            var low = 0
            var high = chapters.count
            while low < high {
                let middle = (low + high) / 2
                if chapters[middle].paragraphs.lowerBound <= paragraph { low = middle + 1 } else { high = middle }
            }
            return low > 0 ? low - 1 : nil
        }
        for (entry, ordinal) in zip(outline, ordinals) where ordinal < total {
            guard let target = result.targets[ordinal], let chapterIndex = chapter(holding: target.paragraph) else { continue }
            let offset = contents.offset(in: chapters[chapterIndex], paragraph: target.paragraph, offset: target.offset)
            contents.toc.append(TOCEntry(
                title: entry.title, level: max(0, entry.depth - chapterDepth), chapterIndex: chapterIndex, utf16Offset: offset))
        }
        contents.usesBookmarks = true
        return contents
    }
}
