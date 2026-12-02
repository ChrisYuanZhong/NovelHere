import CoreModel
import Foundation
import TXTImport

/// Where a document's chapters start, what the contents list holds, and which paragraphs
/// are headings.
struct DOCXChapterPlan: Sendable {
    struct Entry: Sendable, Equatable {
        var title: String
        var level: Int
        /// The block the entry points at; nil for the chapter's start.
        var block: Int?
    }

    struct Chapter: Sendable {
        var blocks: Range<Int>
        var title: String
        var entries: [Entry]
        var isFrontMatter: Bool
    }

    var chapters: [Chapter]
    /// Block index -> heading level (1...6), for every block set as a heading.
    var headingLevels: [Int: Int]
}

/// Splits a document into chapters.
///
/// 1. Paragraphs in a heading style start chapters: those at the top-most outline level
///    present (Heading 1, as a rule) and those in the Title style. A top-most level used only
///    once (the book's title in Heading 1 above chapters in Heading 2) takes the next level
///    down with it (`chapterLevel(_:)`); chapter starts are all at contents level 0. Lower
///    outline levels stay inside their chapter as headings (h = outline level + 1) and
///    contents entries.
/// 2. A document without outline headings gets its chapter headings from the TXT importer's
///    rules (`ChapterRule.defaults`: 第X章, "Chapter 1", ...) over its paragraphs, as a TXT
///    book would, with the same treatment of volumes, repeated headings and contents lists.
///    So does untitled text before the first heading, and any stretch under a heading
///    longer than `maxChapterLength` (which the heading styles would leave whole) when the
///    rules find at least `minimumTypedChapters` headings in it: a manuscript with only its
///    title in Heading 1, or its parts, above chapters typed as plain paragraphs. Chapters
///    found under a heading used more than once (a part) are a level below it.
/// 3. Untitled text (before the first heading, or a document with none), and chapters found
///    by those rules, longer than `maxChapterLength` are cut into parts of about
///    `splitLength` at paragraph boundaries, as TXT books are; chapters under a heading
///    style are left whole, as EPUB chapters are.
enum DOCXChapterPlanner {
    struct Options: Sendable {
        var rules = ChapterRule.defaults
        var maxTitleLength = 60
        var splitLength = 6_000
        var maxChapterLength = 20_000
        /// Untitled text before the first heading no longer than this is front matter.
        var frontMatterMaxLength = 1_000
    }

    /// This many rule-found headings in a row, each with nothing under it, are a contents list.
    static let contentsListMinimum = 3
    /// Rule-found headings a long stretch under a heading style needs before they are taken
    /// for its chapters: one alone is more likely a line of the text that looks like one.
    static let minimumTypedChapters = 2

    private enum StartKind: Equatable {
        case title
        case outline(Int)
        case rule(ChapterRule.Kind)
    }

    private struct Start {
        var block: Int
        /// The blocks of the heading (one Word paragraph cut by line breaks).
        var end: Int
        var title: String
        var kind: StartKind
    }

    private struct Stretch {
        var start: Start?
        var blocks: Range<Int>
        var isContentsList = false
    }

    static func plan(_ blocks: [DOCXBlock], options: Options = Options()) -> DOCXChapterPlan {
        var headingLevels: [Int: Int] = [:]
        var inner: [Int: DOCXChapterPlan.Entry] = [:]

        // Headings by style: the blocks of one paragraph together, when they hold text.
        var styled: [Start] = []
        var index = 0
        while index < blocks.count {
            var end = index + 1
            while end < blocks.count, blocks[end].paragraph == blocks[index].paragraph { end += 1 }
            if let heading = blocks[index].format.heading {
                let title = line(blocks[index..<end].map(\.plainText).joined(separator: " "))
                if !title.isEmpty {
                    let kind: StartKind = switch heading {
                    case .title: .title
                    case .outline(let level): .outline(level)
                    }
                    styled.append(Start(block: index, end: end, title: title, kind: kind))
                }
            }
            index = end
        }

        // Every paragraph in the Title style is set as a heading, a title page's second
        // Title line too.
        for heading in styled where heading.kind == .title {
            for block in heading.block..<heading.end { headingLevels[block] = 1 }
        }

        var starts: [Start] = []
        let outlineLevels = styled.compactMap { start -> Int? in
            if case .outline(let level) = start.kind { level } else { nil }
        }
        let matchers = ruleMatchers(options)
        var outlineCounts: [Int: Int] = [:]
        for level in outlineLevels { outlineCounts[level, default: 0] += 1 }
        let chapterLevel = chapterLevel(outlineLevels)
        // Blocks of the styled starts with typed chapters under them.
        var typedParents: Set<Int> = []
        // Typed chapter starts under a heading used more than once: a part's chapters.
        var partChapters: Set<Int> = []
        if let chapterLevel {
            for heading in styled {
                switch heading.kind {
                case .outline(let level) where level > chapterLevel:
                    for block in heading.block..<heading.end { headingLevels[block] = min(level + 1, 6) }
                    inner[heading.block] = .init(title: heading.title, level: level - chapterLevel, block: heading.block)
                default:
                    starts.append(heading)
                }
            }
            // Chapters typed as plain paragraphs in what the heading styles leave whole.
            let styledBlocks = Set(styled.flatMap { $0.block..<$0.end })
            var typed: [Start] = []
            for position in -1..<starts.count {
                let parent = position < 0 ? nil : starts[position]
                let lower = parent?.end ?? 0
                let upper = position + 1 < starts.count ? starts[position + 1].block : blocks.count
                guard lower < upper else { continue }
                // Untitled text is read as a document without heading styles is; a stretch
                // under a heading only when it is too long to be one chapter.
                if parent != nil, length(of: lower..<upper, in: blocks) <= options.maxChapterLength { continue }
                let found = ruleHeadings(
                    blocks, in: lower..<upper, excluding: styledBlocks, matchers: matchers, options: options)
                guard found.count >= (parent == nil ? 1 : minimumTypedChapters) else { continue }
                typed += found
                guard let parent else { continue }
                typedParents.insert(parent.block)
                if case .outline(let level) = parent.kind, outlineCounts[level, default: 0] > 1 {
                    partChapters.formUnion(found.map(\.block))
                }
            }
            starts = (starts + typed).sorted { $0.block < $1.block }
        } else {
            let titles = styled.filter { $0.kind == .title }
            let titleBlocks = Set(titles.flatMap { $0.block..<$0.end })
            let found = ruleHeadings(blocks, in: blocks.indices, excluding: titleBlocks, matchers: matchers, options: options)
            starts = (titles + found).sorted { $0.block < $1.block }
        }

        var stretches = makeStretches(starts, count: blocks.count)
        stretches = foldingContentsLists(stretches, blocks: blocks)
        let nested = starts.contains { $0.kind == .rule(.volume) } && starts.contains { $0.kind == .rule(.chapter) }

        var chapters: [DOCXChapterPlan.Chapter] = []
        var insideVolume = false
        for stretch in stretches {
            var level = 0
            if let start = stretch.start {
                switch start.kind {
                case .title:
                    break
                case .outline(let outline):
                    level = 0
                    for block in start.block..<start.end { headingLevels[block] = min(outline + 1, 6) }
                case .rule(let kind):
                    if kind == .volume { insideVolume = true }
                    level = nested && insideVolume && kind == .chapter ? 1 : 0
                    if partChapters.contains(start.block) { level += 1 }
                    for block in start.block..<start.end { headingLevels[block] = min(level + 1, 6) }
                }
            }
            let isWhole: Bool = switch stretch.start?.kind {
            case .title, .outline: true
            default: stretch.isContentsList
            }
            let parts = isWhole ? [stretch.blocks] : split(stretch.blocks, blocks: blocks, options: options)
            for (number, part) in parts.enumerated() {
                var entries: [DOCXChapterPlan.Entry] = []
                if let start = stretch.start {
                    if number == 0 { entries.append(.init(title: start.title, level: level, block: nil)) }
                }
                let innerEntries = part.compactMap { inner[$0] }
                // Untitled text gets an untitled entry, so it can be reached, unless a
                // heading inside it can.
                if stretch.start == nil, !stretch.isContentsList, innerEntries.isEmpty {
                    entries.append(.init(title: "", level: 0, block: nil))
                }
                entries += innerEntries
                chapters.append(.init(
                    blocks: part, title: stretch.start?.title ?? "", entries: entries,
                    isFrontMatter: stretch.isContentsList))
            }
        }

        // Short untitled text before the first chapter, or a short title page (in the Title
        // style, or under a heading above the chapters' level, or under a heading used once
        // above typed chapters), is front matter.
        let isTitlePage: Bool = switch stretches.first?.start?.kind {
        case nil, .title: true
        case .outline(let level):
            level < chapterLevel ?? 0
                || (typedParents.contains(stretches[0].start?.block ?? -1) && outlineCounts[level, default: 0] == 1)
        case .rule: false
        }
        if chapters.count > 1, isTitlePage, let first = stretches.first, first.blocks == chapters[0].blocks,
           length(of: first.blocks, in: blocks) <= options.frontMatterMaxLength {
            chapters[0].isFrontMatter = true
        }
        return DOCXChapterPlan(chapters: chapters, headingLevels: headingLevels)
    }

    /// The deepest outline level that starts chapters: the top-most level present, unless
    /// that level is used once (a book's own title set in Heading 1 above chapters in
    /// Heading 2), in which case the next level down too, and so on to the first level used
    /// more than once. Nil without outline headings.
    private static func chapterLevel(_ levels: [Int]) -> Int? {
        var counts: [Int: Int] = [:]
        for level in levels { counts[level, default: 0] += 1 }
        let present = counts.keys.sorted()
        guard let top = present.first else { return nil }
        return present.first { counts[$0, default: 0] > 1 } ?? top
    }

    // MARK: Headings by the TXT rules

    private typealias RuleMatcher = (expression: NSRegularExpression, kind: ChapterRule.Kind)

    private static func ruleMatchers(_ options: Options) -> [RuleMatcher] {
        options.rules.compactMap { rule in
            guard rule.isEnabled, let expression = try? NSRegularExpression(pattern: rule.pattern) else { return nil }
            return (expression, rule.kind)
        }
    }

    /// The chapter headings the TXT rules find among `range`'s blocks, `excluded` ones
    /// (headings by style) left out.
    private static func ruleHeadings(
        _ blocks: [DOCXBlock], in range: Range<Int>, excluding excluded: Set<Int>, matchers: [RuleMatcher],
        options: Options
    ) -> [Start] {
        var starts: [Start] = []
        var lastTitle: String?
        var bodySinceLast = true
        for index in range where !excluded.contains(index) {
            let block = blocks[index]
            let text = line(block.plainText)
            guard !text.isEmpty else { continue }
            let length = text.utf16.count
            let range = NSRange(location: 0, length: length)
            if length <= options.maxTitleLength,
               let kind = matchers.first(where: { $0.0.firstMatch(in: text, range: range) != nil })?.1 {
                // Some documents print every heading twice; the repeat stays as text.
                if !(lastTitle == text && !bodySinceLast) {
                    starts.append(Start(block: index, end: index + 1, title: text, kind: .rule(kind)))
                    lastTitle = text
                    bodySinceLast = false
                    continue
                }
            }
            bodySinceLast = true
        }
        return starts
    }

    // MARK: Stretches and parts

    /// The stretches between chapter starts; text before the first is untitled. A start
    /// right after a Title-style start with nothing between them (a title page's subtitle
    /// lines in the Title style) joins it.
    private static func makeStretches(_ starts: [Start], count: Int) -> [Stretch] {
        var stretches: [Stretch] = []
        let firstBlock = starts.first?.block ?? count
        if firstBlock > 0 { stretches.append(Stretch(start: nil, blocks: 0..<firstBlock)) }
        for (position, start) in starts.enumerated() {
            let end = position + 1 < starts.count ? starts[position + 1].block : count
            if start.kind == .title, let last = stretches.last, last.start?.kind == .title,
               last.blocks.upperBound == start.block, last.start?.end == start.block {
                stretches[stretches.count - 1].blocks = last.blocks.lowerBound..<end
                continue
            }
            stretches.append(Stretch(start: start, blocks: start.block..<end))
        }
        return stretches
    }

    /// Many documents open with every chapter title in a row (a contents list typed out).
    /// Taken for chapters, each title would be an empty chapter; such a run becomes one
    /// untitled front-matter stretch, joined to the untitled text before it.
    private static func foldingContentsLists(_ stretches: [Stretch], blocks: [DOCXBlock]) -> [Stretch] {
        func isHeadingOnly(_ stretch: Stretch) -> Bool {
            guard let start = stretch.start, case .rule = start.kind else { return false }
            return stretch.blocks.upperBound == start.end
        }
        var folded: [Stretch] = []
        var index = 0
        while index < stretches.count {
            var end = index
            while end < stretches.count, isHeadingOnly(stretches[end]) { end += 1 }
            guard end - index >= contentsListMinimum else {
                folded.append(stretches[index])
                index += 1
                continue
            }
            var list = Stretch(start: nil, blocks: stretches[index].blocks.lowerBound..<stretches[end - 1].blocks.upperBound)
            list.isContentsList = true
            if let front = folded.last, front.start == nil, !front.isContentsList {
                list.blocks = front.blocks.lowerBound..<list.blocks.upperBound
                folded.removeLast()
            }
            folded.append(list)
            index = end
        }
        return folded
    }

    /// A stretch longer than `maxChapterLength`, cut into parts of whole blocks of about
    /// `splitLength`; a remainder under a quarter of it joins the last part.
    private static func split(_ range: Range<Int>, blocks: [DOCXBlock], options: Options) -> [Range<Int>] {
        guard length(of: range, in: blocks) > options.maxChapterLength else { return [range] }
        var parts: [(range: Range<Int>, length: Int)] = []
        for index in range {
            let blockLength = length(of: index..<index + 1, in: blocks)
            if let last = parts.last, last.length + 1 + blockLength <= options.splitLength {
                parts[parts.count - 1] = (last.range.lowerBound..<index + 1, last.length + 1 + blockLength)
            } else {
                parts.append((index..<index + 1, blockLength))
            }
        }
        if parts.count > 1, let last = parts.last, last.length < options.splitLength / 4 {
            parts.removeLast()
            parts[parts.count - 1].range = parts[parts.count - 1].range.lowerBound..<last.range.upperBound
        }
        return parts.map(\.range)
    }

    /// About the UTF-16 length the blocks will have as text.
    private static func length(of range: Range<Int>, in blocks: [DOCXBlock]) -> Int {
        var total = 0
        for index in range {
            for inline in blocks[index].inlines {
                switch inline {
                case .text(let text, _): total += text.utf16.count
                case .image: total += 1
                case .noteReference, .noteMark: total += 3
                }
            }
            total += 1
        }
        return max(total - 1, 0)
    }

    private static func line(_ text: String) -> String {
        TextNormalizer.normalizeLine(text)
    }
}
