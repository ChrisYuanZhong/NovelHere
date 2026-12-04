import CoreModel
import EPUBImport
import Foundation
import TXTImport

/// Converts the bodies of an FB2 document into chapters and their table of contents.
///
/// - The main body's top-level sections are the chapters. A single top-level section that
///   only holds sections (after its title, epigraphs, image and annotation) is a wrapper: its
///   head stays with the text before it, and its sections become the chapters, one level
///   deeper when it has a title. Text before the first section is a chapter of its own. A
///   lone section whose sections are all scenes (below) is no wrapper when it is titled as a
///   chapter or is no longer than one (`ChapterCut.maxChapterLength`): a book of one chapter
///   stays one chapter (`isLoneWrapper(_:)`).
/// - A section that would be a chapter but is a **part** is cut into its chapters (PLAN
///   4.9): one longer than `ChapterCut.maxChapterLength` (TXT's longest chapter) that
///   holds at least `minimumPartChapters` sections naming chapters
///   (`SectionTitle.namesChapter`: titled, not by signs alone, and not numbered inside a
///   section titled as a chapter, which are its scenes; a section titled by its number
///   alone that is longer than `SectionTitle.numberedPartLength` is a part numbered as its
///   chapters are). When its
///   only section is a wrapper (an untitled section around its chapters, say), the
///   wrapper's sections count, as `split` descends into it (`partSections(of:)`). Its head
///   (title, epigraphs, any text before its first section) becomes a short chapter of its
///   own, and each of its sections a chapter one level deeper when it has a title; a
///   section of a part may be a part again, `maxWrapperDepth` deep. Shorter sections, and
///   chapters whose sections are scenes (untitled, "* * *", "1" under "Chapter 3" or "3.
///   The Storm"), stay whole: a chapter is never cut into its scenes.
///   What stays over the limit is not cut into parts (`ChapterCut.splitLength`) as TXT's
///   chapters are: the scrolling reader joins parts only for the formats cut so
///   (`ChapterJoins` in the app), and FB2 chapters, like EPUB's, never run on, so a cut
///   would show as chapter breaks inside the author's chapter.
/// - Nested sections stay in their chapter, each titled one a TOC entry at its offset. TOC
///   levels count the titled sections around an entry; headings are one deeper (h1 for a
///   chapter title).
/// - Each other body (notes, comments) becomes one chapter at the end, its notes' titles in
///   bold rather than headings: a note number is no place to navigate to. An untitled one
///   is titled in the book's language (`notesTitle(language:)`).
///
/// Formatting follows the FB2 markup (decision 70): emphasis, strong, strikethrough, sub and
/// superscript; subtitles centered and bold; poems, cites and epigraphs set off as quotes,
/// poems unindented; text authors (and a poem's date) set flush right. A note reference
/// (`<a type="note">`) is raised, as FB2 readers draw it; one written as a bare number
/// becomes "[n]", as DOCX references are, so listening leaves it out (`BuiltInTTSRules`)
/// rather than reading "steps1" as "steps one".
///
/// The tree is walked with an explicit stack, not by recursion: a file nested as deep as
/// libxml2 allows would otherwise run a worker thread out of stack in a debug build.
struct FB2Converter {
    typealias Kind = ChapterContent.StyleRun.Kind

    /// Entity text (from the document's own DTD) one book may add, in UTF-16 units.
    static let entityTextBudget = 65_536
    /// Wrappers and parts descended through at most.
    static let maxWrapperDepth = 8
    /// Sections naming chapters a section longer than TXT's longest chapter
    /// (`ChapterCut.maxChapterLength`, in UTF-16 units of text, about) needs to be a part.
    static let minimumPartChapters = 2
    /// The longest title kept for the contents.
    static let maxTitleLength = 200

    /// What a notes body is called when it has no title of its own, in the book's language
    /// (`<title-info><lang>`, a BCP 47 tag): the title is the book's text, shown and read
    /// out with it, so a Chinese book's notes are "注释" and a Japanese book's "注". Any
    /// other language, or none, gets "Notes".
    static func notesTitle(language: String?) -> String {
        let primary = language?.split(whereSeparator: { $0 == "-" || $0 == "_" }).first?.lowercased() ?? ""
        switch primary {
        case "zh": return "注释"
        case "ja": return "注"
        default: return "Notes"
        }
    }

    private let binaryIDs: Set<String>
    /// The book's language, for the title of an untitled notes body.
    private let language: String?
    private var entityBudget = FB2Converter.entityTextBudget

    private(set) var chapters: [ChapterContent] = []
    private(set) var toc: [TOCEntry] = []

    private var current = Chapter(role: .front)
    /// Index of the chapter made from the text before the first section, if it had text.
    private var frontChapterIndex: Int?
    private var anchorCount = 0
    /// Inline runs open now, by kind: a run nested in one of its own kind is not repeated.
    private var openRuns: [Kind: Int] = [:]
    /// Inside a paragraph (`p`, `v`, a subtitle ...): an image here is inline.
    private var paragraphDepth = 0
    /// Inside a quote block: a block inside one is not marked again.
    private var quoteDepth = 0

    private struct Chapter {
        enum Role { case front, section, notes }
        var role: Role
        var builder = ChapterTextBuilder()
        var title = ""
        /// The chapter's own entry, at its start.
        var ownEntry: (title: String, level: Int)?
        /// Entries inside the chapter, by the anchor that marks their place.
        var entries: [(title: String, level: Int, anchor: String)] = []
    }

    /// One step of the walk.
    private enum Step {
        /// A node to write; `level` is the TOC level a section met here gets.
        case visit(LXNode, level: Int)
        /// A title's paragraphs, all marked `kind`.
        case title(LXNode, kind: Kind)
        /// What to do once an element's children are written.
        case close(Closing)
    }

    private enum Closing {
        case paragraph(start: Int, marking: [Kind])
        case title(start: Int, kind: Kind)
        case quote(start: Int, marking: [Kind])
        case run(start: Int, kind: Kind)
        case block
    }

    init(binaryIDs: Set<String>, language: String?) {
        self.binaryIDs = binaryIDs
        self.language = language
    }

    // MARK: Bodies

    mutating func convertMainBody(_ body: LXNode) {
        current = Chapter(role: .front)
        split(body, level: 0, depth: 0)
        finishChapter()
        // The text before the first section is the title page when it is short (TXT's front matter).
        if frontChapterIndex == 0, chapters.count > 1, chapters[0].text.utf16.count <= ChapterCut.frontMatterMaxLength {
            chapters[0].isFrontMatter = true
        }
    }

    mutating func convertNotesBody(_ body: LXNode) {
        finishChapter()
        let title = body.child(named: "title").map(Self.titleLine) ?? ""
        current = Chapter(role: .notes)
        current.title = title.isEmpty ? Self.notesTitle(language: language) : title
        current.ownEntry = (current.title, 0)
        walk(body.children.map { child in
            child.isElement && child.name == "title" ? .title(child, kind: .heading(level: 1)) : .visit(child, level: 0)
        })
        finishChapter()
    }

    /// Writes a container's children: each section starts a chapter at `level`, other content
    /// goes into the chapter being written. A single wrapper section is descended into, its
    /// head added to the chapter being written; a part is descended into, its head a chapter
    /// of its own.
    private mutating func split(_ container: LXNode, level: Int, depth: Int) {
        let sections = container.children(named: "section")
        let descends = depth < Self.maxWrapperDepth
        let wrapper = descends && sections.count == 1 && Self.isLoneWrapper(sections[0])
        for child in container.children {
            switch child.isElement ? child.name : "" {
            case "section" where wrapper:
                let entered = enterSection(child, level: level, isChapter: false)
                walk(entered.title.map { [$0] } ?? [])
                split(child, level: entered.childLevel, depth: depth + 1)
            case "section" where descends && Self.isPart(child):
                finishChapter()
                current = Chapter(role: .section)
                let entered = enterSection(child, level: level, isChapter: true)
                walk(entered.title.map { [$0] } ?? [])
                split(child, level: entered.childLevel, depth: depth + 1)
            case "section":
                finishChapter()
                current = Chapter(role: .section)
                let entered = enterSection(child, level: level, isChapter: true)
                walk((entered.title.map { [$0] } ?? []) + sectionContent(child, level: entered.childLevel))
            case "title" where depth == 0:
                // The body's own title: the book's title page.
                let line = Self.titleLine(child)
                if current.role == .front, current.title.isEmpty, !line.isEmpty { current.title = line }
                walk([.title(child, kind: .heading(level: 1))])
            case "title":
                // A wrapper's or a part's title, written by `enterSection`.
                break
            default:
                walk([.visit(child, level: level)])
            }
        }
    }

    /// A section that holds sections and nothing but a head before them.
    private static func isWrapper(_ section: LXNode) -> Bool {
        var hasSection = false
        for child in section.children {
            switch child.kind {
            case .element:
                switch child.name {
                case "section": hasSection = true
                case "title", "epigraph", "image", "annotation": continue
                default: return false
                }
            case .text:
                guard child.text.allSatisfy(\.isWhitespace) else { return false }
            case .entityReference:
                return false
            case .other:
                continue
            }
        }
        return hasSection
    }

    /// A lone section that `split` descends into as the book's wrapper: one that holds only
    /// sections (`isWrapper`), unless all of them are scenes (none names a chapter,
    /// `SectionTitle.namesChapter`) and the section is a chapter by its title or no longer
    /// than `ChapterCut.maxChapterLength`. So "Chapter 1" over "* * *" scenes, or a short
    /// story in untitled scenes, stays one chapter, while a long book in one untitled
    /// section of untitled chapters is still cut into them.
    private static func isLoneWrapper(_ section: LXNode) -> Bool {
        guard isWrapper(section) else { return false }
        let length = textLength(of: section, over: SectionTitle.numberedPartLength)
        let isChapter = SectionTitle.isChapter(title(of: section), length: length)
        let holdsChapters = section.children(named: "section").contains {
            SectionTitle.namesChapter(title(of: $0), underChapter: isChapter)
        }
        return holdsChapters || !(isChapter || length <= ChapterCut.maxChapterLength)
    }

    /// A section too long for one chapter that holds chapters: longer than
    /// `ChapterCut.maxChapterLength`, with at least `minimumPartChapters` sections that name
    /// chapters rather than scenes (`partSections(of:)`).
    private static func isPart(_ section: LXNode) -> Bool {
        let sections = partSections(of: section)
        // Fewer sections that could name chapters under any title: no part, whatever its length.
        guard sections.count(where: { SectionTitle.namesChapter(title(of: $0), underChapter: false) })
            >= minimumPartChapters
        else { return false }
        let length = textLength(of: section, over: SectionTitle.numberedPartLength)
        guard length > ChapterCut.maxChapterLength else { return false }
        let isChapter = SectionTitle.isChapter(title(of: section), length: length)
        return sections.count(where: { SectionTitle.namesChapter(title(of: $0), underChapter: isChapter) })
            >= minimumPartChapters
    }

    /// The sections that would be a part's chapters: its own, or, when it holds one wrapper
    /// alone (`isWrapper`; an untitled section around its chapters, say), the wrapper's, as
    /// `split` descends into it.
    private static func partSections(of section: LXNode) -> [LXNode] {
        var sections = section.children(named: "section")
        var depth = 0
        while depth < maxWrapperDepth, sections.count == 1, isWrapper(sections[0]) {
            sections = sections[0].children(named: "section")
            depth += 1
        }
        return sections
    }

    /// A section's title in one line; "" when it has none.
    private static func title(of section: LXNode) -> String {
        section.child(named: "title").map(titleLine) ?? ""
    }

    /// About the UTF-16 length of the text a node becomes: its characters with each run of
    /// white space as one, and a line break for each paragraph and picture. Counting stops
    /// once it passes `limit`. The tree is walked with a stack, as `walk` does.
    static func textLength(of node: LXNode, over limit: Int) -> Int {
        var total = 0
        var stack = [node]
        while total <= limit, let next = stack.popLast() {
            switch next.kind {
            case .text:
                total += collapsedLength(next.text)
            case .element:
                switch next.name {
                case "binary", "description", "stylesheet": continue
                case "p", "v", "subtitle", "text-author", "date", "td", "th", "image": total += 1
                default: break
                }
                // The order does not matter to a count.
                stack.append(contentsOf: next.children)
            case .entityReference, .other:
                continue
            }
        }
        return total
    }

    /// The UTF-16 length of `text` with each run of white space as one; none for white
    /// space alone (the markup's indentation).
    private static func collapsedLength(_ text: String) -> Int {
        var length = 0
        var hasText = false
        var inSpace = false
        for unit in text.utf16 {
            switch unit {
            case 0x20, 0x09, 0x0A, 0x0D:
                if !inSpace { length += 1 }
                inSpace = true
            default:
                length += 1
                hasText = true
                inSpace = false
            }
        }
        return hasText ? length : 0
    }

    /// Starts a section in the chapter being written and records its TOC entry: the
    /// chapter's own, or, for a titled one inside, an entry at its offset. Returns the step
    /// that writes its title as a heading, and the level its subsections get.
    private mutating func enterSection(_ section: LXNode, level: Int, isChapter: Bool) -> (title: Step?, childLevel: Int) {
        current.builder.breakParagraph()
        let titleNode = section.child(named: "title")
        let line = titleNode.map(Self.titleLine) ?? ""
        let titled = !line.isEmpty
        if isChapter {
            current.title = line
            current.ownEntry = (line, level)
        } else if titled {
            let anchor = newAnchor()
            current.builder.addAnchor(anchor)
            current.entries.append((line, level, anchor))
        }
        let title = titleNode.map { Step.title($0, kind: .heading(level: min(level + 1, 6))) }
        return (title, titled ? level + 1 : level)
    }

    /// The steps that write a section's content after its title, in order.
    private func sectionContent(_ section: LXNode, level: Int) -> [Step] {
        var steps: [Step] = []
        for child in section.children where !(child.isElement && child.name == "title") {
            steps.append(.visit(child, level: level))
        }
        steps.append(.close(.block))
        return steps
    }

    private mutating func newAnchor() -> String {
        anchorCount += 1
        return "fb2-toc-\(anchorCount)"
    }

    private mutating func finishChapter() {
        let chapter = current
        current = Chapter(role: .section)
        let finished = chapter.builder.finish()
        guard !finished.text.isEmpty else { return }
        let index = chapters.count
        var ownEntry = chapter.ownEntry
        if chapter.role == .front {
            frontChapterIndex = index
            // Untitled text before the first section gets an (untitled) entry only when
            // nothing else in it can be navigated to.
            ownEntry = !chapter.title.isEmpty ? (chapter.title, 0) : chapter.entries.isEmpty ? ("", 0) : nil
        }
        if let ownEntry {
            toc.append(TOCEntry(title: ownEntry.title, level: ownEntry.level, chapterIndex: index))
        }
        for entry in chapter.entries {
            toc.append(TOCEntry(
                title: entry.title, level: entry.level, chapterIndex: index, utf16Offset: finished.anchors[entry.anchor] ?? 0))
        }
        chapters.append(ChapterContent(
            title: chapter.title, text: finished.text, styleRuns: finished.styleRuns, attachments: finished.attachments))
    }

    // MARK: The walk

    /// Performs `steps` in order, and everything they lead to.
    private mutating func walk(_ steps: [Step]) {
        var stack = Array(steps.reversed())
        while let step = stack.popLast() {
            switch step {
            case .visit(let node, let level):
                visit(node, level: level, stack: &stack)
            case .title(let node, let kind):
                current.builder.breakParagraph()
                stack.append(.close(.title(start: current.builder.rawLength, kind: kind)))
                pushChildren(of: node, level: 0, onto: &stack)
            case .close(let closing):
                close(closing)
            }
        }
    }

    private func pushChildren(of node: LXNode, level: Int, onto stack: inout [Step]) {
        let start = stack.count
        for child in node.children { stack.append(.visit(child, level: level)) }
        stack[start...].reverse()
    }

    private mutating func visit(_ node: LXNode, level: Int, stack: inout [Step]) {
        switch node.kind {
        case .text:
            appendText(node.text)
        case .entityReference:
            appendEntity(node)
        case .other:
            return
        case .element:
            visitElement(node, level: level, stack: &stack)
        }
    }

    private mutating func visitElement(_ node: LXNode, level: Int, stack: inout [Step]) {
        switch node.name {
        case "p", "v":
            openParagraph(node, marking: [], stack: &stack)
        case "subtitle":
            openParagraph(node, marking: [.alignment(.center), .strong], stack: &stack)
        case "text-author", "date":
            openParagraph(node, marking: [.alignment(.trailing)], stack: &stack)
        case "td":
            openParagraph(node, marking: [], stack: &stack)
        case "th":
            openParagraph(node, marking: [.strong], stack: &stack)
        case "empty-line":
            current.builder.breakParagraph()
        case "title":
            // A poem's, a stanza's or a note's title.
            stack.append(.title(node, kind: .strong))
        case "section" where current.role != .notes:
            let entered = enterSection(node, level: level, isChapter: false)
            stack.append(contentsOf: sectionContent(node, level: entered.childLevel).reversed())
            if let title = entered.title { stack.append(title) }
        case "epigraph", "cite":
            openQuote(node, marking: [], stack: &stack)
        case "poem":
            openQuote(node, marking: [.noIndent], stack: &stack)
        case "section", "stanza", "annotation", "table", "tr":
            current.builder.breakParagraph()
            stack.append(.close(.block))
            pushChildren(of: node, level: level, onto: &stack)
        case "image":
            image(node)
        case "binary", "description", "stylesheet":
            return
        default:
            openInline(node, level: level, stack: &stack)
        }
    }

    /// One paragraph and its inline content; `marking` covers all of it. A paragraph inside
    /// a paragraph (only in broken files) is just its text.
    private mutating func openParagraph(_ node: LXNode, marking: [Kind], stack: inout [Step]) {
        if paragraphDepth == 0 {
            current.builder.breakParagraph()
            paragraphDepth += 1
            stack.append(.close(.paragraph(start: current.builder.rawLength, marking: marking)))
        }
        pushChildren(of: node, level: 0, onto: &stack)
    }

    /// A block set off from the body: an epigraph, a cite, a poem.
    private mutating func openQuote(_ node: LXNode, marking: [Kind], stack: inout [Step]) {
        current.builder.breakParagraph()
        quoteDepth += 1
        stack.append(.close(.quote(start: current.builder.rawLength, marking: marking)))
        pushChildren(of: node, level: 0, onto: &stack)
    }

    private mutating func openInline(_ node: LXNode, level: Int, stack: inout [Step]) {
        let kind: Kind?
        var noteNumber: Substring?
        switch node.name {
        case "emphasis": kind = .emphasis
        case "strong": kind = .strong
        case "strikethrough": kind = .strikethrough
        case "sub": kind = .subscript
        case "sup": kind = .superscript
        case "a" where Self.isNoteReference(node):
            kind = .superscript
            noteNumber = Self.bareNumber(node.textContent)
        // `code`, `style` (a named style), other links (they keep their text) and anything
        // unknown: the text only.
        default: kind = nil
        }
        if let kind {
            openRuns[kind, default: 0] += 1
            stack.append(.close(.run(start: current.builder.rawLength, kind: kind)))
        }
        if let noteNumber {
            current.builder.append("[\(noteNumber)]")
        } else {
            pushChildren(of: node, level: level, onto: &stack)
        }
    }

    /// A link to a note: `type="note"` (FB2 2.0 leaves the attribute unprefixed).
    private static func isNoteReference(_ link: LXNode) -> Bool {
        let type = link.attribute("type") ?? link.attribute("type", prefix: "l") ?? link.attribute("type", prefix: "xlink")
        return type?.trimmingCharacters(in: .whitespaces).lowercased() == "note"
    }

    /// The digits of a marker that is a bare number ("1", " 12 "); nil for any other.
    private static func bareNumber(_ marker: String) -> Substring? {
        let trimmed = marker.trimmingCharacters(in: .whitespacesAndNewlines)[...]
        guard (1...4).contains(trimmed.count), trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return trimmed
    }

    private mutating func close(_ closing: Closing) {
        switch closing {
        case .paragraph(let start, let marking):
            paragraphDepth -= 1
            for kind in marking { current.builder.addRun(kind, from: start) }
            current.builder.breakParagraph()
        case .title(let start, let kind):
            current.builder.addRun(kind, from: start)
            current.builder.breakParagraph()
        case .quote(let start, let marking):
            quoteDepth -= 1
            if quoteDepth == 0 { current.builder.addRun(.block(.quote, accent: nil), from: start) }
            for kind in marking { current.builder.addRun(kind, from: start) }
            current.builder.breakParagraph()
        case .run(let start, let kind):
            let open = (openRuns[kind] ?? 1) - 1
            openRuns[kind] = open > 0 ? open : nil
            if open == 0 { current.builder.addRun(kind, from: start) }
        case .block:
            current.builder.breakParagraph()
        }
    }

    // MARK: Content

    private mutating func image(_ node: LXNode) {
        guard let id = FB2Book.binaryID(href: FB2Book.href(of: node)), binaryIDs.contains(id) else { return }
        let alt = node.attribute("alt") ?? node.attribute("title")
        if paragraphDepth > 0 {
            current.builder.appendAttachment(resourceName: id, altText: alt)
        } else {
            // A block image is a paragraph of its own.
            current.builder.breakParagraph()
            current.builder.appendAttachment(resourceName: id, altText: alt)
            current.builder.breakParagraph()
        }
    }

    /// XML text: its line breaks are spaces (paragraphs are elements in FB2).
    private mutating func appendText(_ text: String) {
        guard text.unicodeScalars.contains(where: Self.isLineBreak) else {
            current.builder.append(text)
            return
        }
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            scalars.append(Self.isLineBreak(scalar) ? " " : scalar)
        }
        current.builder.append(String(scalars))
    }

    private static func isLineBreak(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029: true
        default: false
        }
    }

    /// A name the book's own DTD defines for some text: kept, within the book's budget.
    /// References to other entities are never expanded (`LXNode.internalEntityText`).
    private mutating func appendEntity(_ node: LXNode) {
        guard let text = node.internalEntityText, text.utf16.count <= entityBudget else { return }
        entityBudget -= text.utf16.count
        appendText(text)
    }

    // MARK: Titles

    /// A title on one line, for the contents: its paragraphs joined with spaces.
    static func titleLine(_ title: LXNode) -> String {
        var parts: [String] = []
        for child in title.children where child.isElement && child.name == "p" {
            let line = TextNormalizer.normalizeLine(child.textContent)
            if !line.isEmpty { parts.append(line) }
        }
        var line = parts.isEmpty ? TextNormalizer.normalizeLine(title.textContent) : parts.joined(separator: " ")
        line.unicodeScalars.removeAll { $0 == "\u{FFFC}" }
        return line.count > maxTitleLength ? String(line.prefix(maxTitleLength)) : line
    }
}
