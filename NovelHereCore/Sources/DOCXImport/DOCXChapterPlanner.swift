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
        /// The chapter is the last part of its stretch (or the whole of it): the notes its
        /// stretch refers to follow it.
        var endsStretch = true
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
///    down with it, unless that level names no chapters, only the heading's scenes
///    (`chapterLevel(_:blocks:)`); these chapter starts are at contents level 0. Lower
///    outline levels stay inside their chapter as headings (h = outline level + 1) and
///    contents entries, except in a **part** (PLAN 4.9): a chapter longer than
///    `maxChapterLength` whose next heading level holds at least `minimumPartChapters`
///    headings naming chapters (`SectionTitle.namesChapter`: not signs alone, and not
///    numbers inside a chapter, which are its scenes; a heading of a number alone over
///    `SectionTitle.numberedPartLength` is a part numbered as its chapters are). Each heading
///    of that level then starts a chapter one contents level below the part, and the part
///    keeps its head (its heading and the text before the first of them) as a short chapter;
///    a part's chapter may be a part again (`descendingParts`). So Heading 1 parts over
///    Heading 2 chapters become their chapters when the parts are long, and stay whole when
///    they are short.
/// 2. A document without outline headings gets its chapter headings from the TXT importer's
///    rules (`ChapterRule.defaults`: 第X章, "Chapter 1", ...) over its paragraphs, as a TXT
///    book would, with the same treatment of volumes, repeated headings and contents lists.
///    So does untitled text before the first heading, and any stretch under a heading
///    longer than `maxChapterLength` that the heading styles leave whole when the rules find
///    at least `minimumTypedChapters` headings in it: a manuscript with only its title in
///    Heading 1, or its parts, above chapters typed as plain paragraphs. Chapters found
///    under a heading used more than once (a part) are a level below it.
/// 3. Every chapter still longer than `maxChapterLength` (a chapter of scenes, a long part
///    without chapters at a heading level, untitled text, chapters found by those rules) is
///    cut into parts of about `splitLength` at paragraph boundaries, as TXT books are; only a
///    contents list folded into the front matter stays whole. The headings inside a chapter
///    cut so get no contents entries, as in RTF, HTML and Markdown (`ChapterSplitter`): a
///    titled entry in a later part would make that part start a chapter of its own
///    (`TXTBook.continuations`), and the scrolling reader would no longer run it on. The
///    chapter's notes follow its last part (`Chapter.endsStretch`).
enum DOCXChapterPlanner {
    /// The sizes default to TXT's (`ChapterCut`).
    struct Options: Sendable {
        var rules = ChapterRule.defaults
        var maxTitleLength = ChapterCut.maxTitleLength
        var splitLength = ChapterCut.splitLength
        var maxChapterLength = ChapterCut.maxChapterLength
        /// Untitled text before the first heading no longer than this is front matter.
        var frontMatterMaxLength = ChapterCut.frontMatterMaxLength
    }

    /// Rule-found headings a long stretch under a heading style needs before they are taken
    /// for its chapters: one alone is more likely a line of the text that looks like one.
    static let minimumTypedChapters = 2
    /// Headings naming chapters a long chapter needs at its next heading level to be a part.
    static let minimumPartChapters = 2
    /// Parts inside parts descended through at most.
    static let maxPartDepth = 8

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
        /// The contents level of a heading-style chapter's entry: 0, or one more for each
        /// part around it.
        var level = 0

        var outlineLevel: Int? {
            if case .outline(let level) = kind { level } else { nil }
        }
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
        let chapterLevel = chapterLevel(styled, blocks: blocks)
        // Blocks of the styled starts with typed chapters under them.
        var typedParents: Set<Int> = []
        // Typed chapter start -> the contents level its parent gives it: one below a heading
        // used more than once (a part), else the parent's own.
        var typedLevels: [Int: Int] = [:]
        if let chapterLevel {
            var innerHeadings: [Start] = []
            for heading in styled {
                switch heading.kind {
                case .outline(let level) where level > chapterLevel:
                    for block in heading.block..<heading.end { headingLevels[block] = min(level + 1, 6) }
                    innerHeadings.append(heading)
                default:
                    starts.append(heading)
                }
            }
            starts = descendingParts(starts, inner: &innerHeadings, blocks: blocks, options: options)
            inner = innerEntries(innerHeadings, starts: starts, chapterLevel: chapterLevel)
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
                let isPart = parent.outlineLevel.map { outlineCounts[$0, default: 0] > 1 } ?? false
                for start in found { typedLevels[start.block] = parent.level + (isPart ? 1 : 0) }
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
                    level = start.level
                    for block in start.block..<start.end { headingLevels[block] = min(outline + 1, 6) }
                case .rule(let kind):
                    if kind == .volume { insideVolume = true }
                    level = (nested && insideVolume && kind == .chapter ? 1 : 0) + typedLevels[start.block, default: 0]
                    for block in start.block..<start.end { headingLevels[block] = min(level + 1, 6) }
                }
            }
            let parts = stretch.isContentsList ? [stretch.blocks] : split(stretch.blocks, blocks: blocks, options: options)
            for (number, part) in parts.enumerated() {
                var entries: [DOCXChapterPlan.Entry] = []
                if let start = stretch.start {
                    if number == 0 { entries.append(.init(title: start.title, level: level, block: nil)) }
                }
                // Headings inside get entries only in a stretch left whole: a titled entry
                // in a later part would end the run-on (`TXTBook.continuations`).
                let innerEntries = parts.count == 1 ? part.compactMap { inner[$0] } : []
                // Untitled text gets an untitled entry, so it can be reached, unless a
                // heading inside it can.
                if stretch.start == nil, !stretch.isContentsList, innerEntries.isEmpty {
                    entries.append(.init(title: "", level: 0, block: nil))
                }
                entries += innerEntries
                chapters.append(.init(
                    blocks: part, title: stretch.start?.title ?? "", entries: entries,
                    isFrontMatter: stretch.isContentsList, endsStretch: number == parts.count - 1))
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
    /// more than once. A heading used once stops the descent when the next level down names
    /// no chapters under it (`SectionTitle.namesChapter`): "Chapter 1" over scenes "1" and
    /// "2", or any title over "* * *", is a document of one chapter, never cut into its
    /// scenes. Nil without outline headings.
    private static func chapterLevel(_ styled: [Start], blocks: [DOCXBlock]) -> Int? {
        var counts: [Int: Int] = [:]
        var firsts: [Int: Start] = [:]
        for heading in styled {
            guard let level = heading.outlineLevel else { continue }
            counts[level, default: 0] += 1
            if firsts[level] == nil { firsts[level] = heading }
        }
        let present = counts.keys.sorted()
        guard let top = present.first else { return nil }
        guard let repeated = present.first(where: { counts[$0, default: 0] > 1 }) else { return top }
        for (position, level) in present.enumerated() where level < repeated {
            guard let heading = firsts[level] else { continue }
            let isChapter = SectionTitle.isChapter(heading.title, length: length(of: heading.block..<blocks.count, in: blocks))
            let next = present[position + 1]
            let namesChapters = styled.contains {
                $0.outlineLevel == next && SectionTitle.namesChapter($0.title, underChapter: isChapter)
            }
            if !namesChapters { return level }
        }
        return repeated
    }

    // MARK: Parts

    /// `starts` with the chapters of every part among them added, in order (PLAN 4.9). A
    /// heading's stretch (to the next start) is a part when it is longer than
    /// `maxChapterLength` and its next heading level (the top-most of `inner` inside it)
    /// holds at least `minimumPartChapters` headings that name chapters rather than scenes
    /// (`SectionTitle.namesChapter`). Every heading of that level then starts a chapter one
    /// contents level below the part and leaves `inner`, and is a part in turn when it is
    /// one, `maxPartDepth` deep. `inner` is in block order, as is the result.
    private static func descendingParts(
        _ starts: [Start], inner: inout [Start], blocks: [DOCXBlock], options: Options
    ) -> [Start] {
        guard !inner.isEmpty else { return starts }
        var promoted: Set<Int> = []
        var result: [Start] = []
        for (position, start) in starts.enumerated() {
            let upper = position + 1 < starts.count ? starts[position + 1].block : blocks.count
            descend(
                start, upTo: upper, inner: inner, promoted: &promoted, blocks: blocks, options: options, depth: 0,
                into: &result)
        }
        inner.removeAll { promoted.contains($0.block) }
        return result
    }

    /// Adds `start` to `result`, and after it its chapters when its stretch, up to `upper`,
    /// is a part.
    private static func descend(
        _ start: Start, upTo upper: Int, inner: [Start], promoted: inout Set<Int>, blocks: [DOCXBlock],
        options: Options, depth: Int, into result: inout [Start]
    ) {
        result.append(start)
        guard depth < maxPartDepth, let level = start.outlineLevel else { return }
        // The headings inside the stretch, after its own: none of them promoted yet, as a
        // promoted heading only ever bounds the stretches it is in.
        let inside = inner[firstIndex(in: inner, atOrAfter: start.end)..<firstIndex(in: inner, atOrAfter: upper)]
        guard let next = inside.compactMap(\.outlineLevel).filter({ $0 > level }).min() else { return }
        let chapters = inside.filter { $0.outlineLevel == next }
        // Fewer headings that could name chapters under any title: no part, whatever its length.
        guard chapters.count(where: { SectionTitle.namesChapter($0.title, underChapter: false) }) >= minimumPartChapters
        else { return }
        let stretchLength = length(of: start.block..<upper, in: blocks)
        guard stretchLength > options.maxChapterLength else { return }
        let isChapter = SectionTitle.isChapter(start.title, length: stretchLength)
        guard chapters.count(where: { SectionTitle.namesChapter($0.title, underChapter: isChapter) }) >= minimumPartChapters
        else { return }
        for (position, chapter) in chapters.enumerated() {
            promoted.insert(chapter.block)
            var chapter = chapter
            chapter.level = start.level + 1
            let end = position + 1 < chapters.count ? chapters[position + 1].block : upper
            descend(
                chapter, upTo: end, inner: inner, promoted: &promoted, blocks: blocks, options: options,
                depth: depth + 1, into: &result)
        }
    }

    /// The index of the first of `headings` (in block order) at `block` or after it.
    private static func firstIndex(in headings: [Start], atOrAfter block: Int) -> Int {
        var low = 0, high = headings.count
        while low < high {
            let middle = (low + high) / 2
            if headings[middle].block < block { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// The contents entries of the headings inside chapters, by block: as many levels below
    /// their chapter's entry as their outline level is below its heading's; below a
    /// chapter-level heading, or with no heading-style chapter around them, below the
    /// chapters' outline level.
    private static func innerEntries(
        _ headings: [Start], starts: [Start], chapterLevel: Int
    ) -> [Int: DOCXChapterPlan.Entry] {
        var entries: [Int: DOCXChapterPlan.Entry] = [:]
        var position = -1
        for heading in headings {
            guard let outline = heading.outlineLevel else { continue }
            while position + 1 < starts.count, starts[position + 1].block <= heading.block { position += 1 }
            var base = (contents: 0, outline: chapterLevel)
            if position >= 0, let startOutline = starts[position].outlineLevel, startOutline >= chapterLevel {
                base = (starts[position].level, startOutline)
            }
            entries[heading.block] = .init(
                title: heading.title, level: base.contents + max(outline - base.outline, 1), block: heading.block)
        }
        return entries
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
    /// Taken for chapters, each title would be an empty chapter; such a run
    /// (`ChapterCut.contentsListMinimum` rule-found headings or more, each with nothing under
    /// it) becomes one untitled front-matter stretch, joined to the untitled text before it.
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
            guard end - index >= ChapterCut.contentsListMinimum else {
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
    /// `splitLength`. A part under a quarter of it takes the next block whatever its length
    /// (a heading never stands alone before a paragraph longer than a part), and a remainder
    /// that short joins the last part.
    private static func split(_ range: Range<Int>, blocks: [DOCXBlock], options: Options) -> [Range<Int>] {
        guard length(of: range, in: blocks) > options.maxChapterLength else { return [range] }
        var parts: [(range: Range<Int>, length: Int)] = []
        for index in range {
            let blockLength = length(of: index..<index + 1, in: blocks)
            if let last = parts.last,
               last.length + 1 + blockLength <= options.splitLength || last.length < options.splitLength / 4 {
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
