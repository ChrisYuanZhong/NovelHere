import CoreModel
import Foundation

/// Turns Markdown, parsed by Foundation with its full syntax (`AttributedString(markdown:)`),
/// into a whole document in the internal model (`RichDocument`).
///
/// The parser leaves the blocks in the runs' presentation intents and puts no line breaks
/// between them; a paragraph ends wherever the innermost block changes.
/// - Headings are `heading` runs; block quotes `block(.quote)`; code blocks
///   `block(.box)`, unindented, one paragraph per line; a thematic break is a centered "⸻"
///   (the parser's own text for it, which no voice reads).
/// - List items are paragraphs that start with "• " or their number ("2. "); a table row is
///   one paragraph, its cells joined by " | ", the header row `strong`.
/// - Emphasis, strong emphasis and strikethrough are kept; inline code and links keep their
///   text only.
/// - Images by relative or remote address are dropped, alt text and all (only the file is
///   imported, and a bracketed alt text would be read aloud); images in `data:` URIs become
///   attachments.
/// - Inline HTML tags are dropped, but for `<br>`, a line break; an HTML block keeps its text,
///   read as HTML reads (`textOfHTML`).
/// - A footnote reference (a `NoteMarker` carrying its note's key, `MarkdownFootnotes`) is
///   "[n]", raised, with the kinds of the text around it. The text's notes are numbered in
///   the order their references are written here, so a reference in text the parser drops
///   takes no number; a marker that names no note (the file's own characters) is text.
struct MarkdownConverter {
    private var builder = ChapterTextBuilder()
    private var merger = RunMerger()
    private let embedded: EmbeddedResources
    private let maxRuns: Int
    /// Style runs marked so far.
    private(set) var runCount = 0
    private var noteReferences: RichDocument.NoteReferences
    /// Note key -> its number: the notes the text has referred to so far, or a note's own
    /// text's numbers, given.
    private(set) var noteNumbers: [Int: Int]
    /// Keys 1 through this are the text's notes, numbered as they are first referred to; 0
    /// for a note's own text, whose numbers are given.
    private let noteCount: Int

    /// The converter of a document's text.
    /// - Parameters:
    ///   - maxRuns: most style runs the document may have (`MarkdownBook.maxRuns`).
    ///   - noteCount: how many notes the text's markers may name (`MarkdownSource.noteCount`).
    init(embedded: EmbeddedResources, maxRuns: Int = .max, noteCount: Int = 0) {
        self.embedded = embedded
        self.maxRuns = maxRuns
        noteReferences = RichDocument.NoteReferences()
        noteNumbers = [:]
        self.noteCount = noteCount
    }

    /// The converter of a footnote's text, whose references write their numbers (key ->
    /// number, the document's `noteNumbers`) and place nothing.
    init(embedded: EmbeddedResources, noteNumbers: [Int: Int]) {
        self.embedded = embedded
        maxRuns = .max
        noteReferences = RichDocument.NoteReferences(anchored: false)
        self.noteNumbers = noteNumbers
        noteCount = 0
    }

    /// The paragraph being written and what it belongs to.
    private struct Paragraph {
        var key: Int
        var cell: Int?
        var start: Int
        var headingLevel: Int?
        var isThematicBreak = false
        var isCode = false
        var isHeaderRow = false
        /// The quote and code blocks it is in.
        var blocks: [Int] = []
    }

    private var paragraph: Paragraph?
    /// The quote and code blocks of the piece being converted: identity -> kind and raw range.
    private var blocks: [Int: (kind: ChapterContent.StyleRun.Kind, range: Range<Int>)] = [:]
    /// List items whose marker has been written.
    private var markedItems: Set<Int> = []

    static let parsingOptions = AttributedString.MarkdownParsingOptions(
        allowsExtendedAttributes: false, interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)

    /// Converts one piece of a Markdown file (`MarkdownSource.parserInputs()`); pieces are added in order.
    /// - Throws: `BookImportError.malformed` when the parser refuses the piece, or when the
    ///   document so far has more than `maxRuns` style runs.
    mutating func add(_ markdown: some StringProtocol) throws {
        let parsed: AttributedString
        do {
            parsed = try AttributedString(markdown: String(markdown), options: Self.parsingOptions)
        } catch {
            throw BookImportError.malformed("the Markdown parser refused the file")
        }
        var unique = -1
        for run in parsed.runs {
            let components = run.presentationIntent?.components ?? []
            let key: Int
            var cell: Int?
            if let innermost = components.first {
                if case .tableCell = innermost.kind, components.count > 1 {
                    key = components[1].identity
                    cell = innermost.identity
                } else {
                    key = innermost.identity
                }
            } else {
                // Text outside any block (an HTML block): a paragraph of its own.
                key = unique
                unique -= 1
            }
            if paragraph?.key != key {
                endParagraph()
                startParagraph(key: key, cell: cell, components: components)
            } else if let cell, paragraph?.cell != cell {
                builder.append(" | ")
                paragraph?.cell = cell
            }
            appendInline(String(parsed[run.range].characters), run: run)
            guard runCount <= maxRuns else { throw BookImportError.malformed("more than \(maxRuns) runs of formatting") }
        }
        endParagraph()
        // Identities start again in the next piece.
        for block in blocks.values { addRun(block.kind, range: block.range) }
        blocks = [:]
        markedItems = []
        guard runCount <= maxRuns else { throw BookImportError.malformed("more than \(maxRuns) runs of formatting") }
    }

    /// The document so far, with the notes of `notes` (number -> text) it refers to.
    mutating func finish(notes: [Int: RichDocument] = [:]) -> RichDocument {
        endParagraph()
        merger.flush(into: &builder)
        return noteReferences.document(builder.finish(), bodies: notes)
    }

    private mutating func mark(_ kind: ChapterContent.StyleRun.Kind, _ range: Range<Int>) {
        if merger.mark(kind, range, in: &builder) { runCount += 1 }
    }

    private mutating func addRun(_ kind: ChapterContent.StyleRun.Kind, range: Range<Int>) {
        runCount += 1
        builder.addRun(kind, range: range)
    }

    // MARK: Blocks

    private mutating func startParagraph(key: Int, cell: Int?, components: [PresentationIntent.IntentType]) {
        var current = Paragraph(key: key, cell: cell, start: builder.rawLength)
        for (index, component) in components.enumerated() {
            switch component.kind {
            case .header(let level):
                if index == 0 { current.headingLevel = min(max(level, 1), 6) }
            case .thematicBreak:
                if index == 0 { current.isThematicBreak = true }
            case .codeBlock:
                if index == 0 { current.isCode = true }
                openBlock(component.identity, kind: .block(.box, accent: nil), at: current.start)
                current.blocks.append(component.identity)
            case .blockQuote:
                openBlock(component.identity, kind: .block(.quote, accent: nil), at: current.start)
                current.blocks.append(component.identity)
            case .tableHeaderRow:
                current.isHeaderRow = true
            case .listItem(let ordinal):
                // The innermost item gets its marker, once, before its first paragraph.
                guard !components[..<index].contains(where: Self.isListItem), !markedItems.contains(component.identity)
                else { break }
                markedItems.insert(component.identity)
                let isOrdered = components.dropFirst(index + 1).first.map { $0.kind == .orderedList } ?? false
                builder.append(isOrdered ? "\(ordinal). " : "• ")
            default:
                break
            }
        }
        paragraph = current
    }

    private static func isListItem(_ component: PresentationIntent.IntentType) -> Bool {
        if case .listItem = component.kind { return true }
        return false
    }

    private mutating func openBlock(_ identity: Int, kind: ChapterContent.StyleRun.Kind, at start: Int) {
        if blocks[identity] == nil { blocks[identity] = (kind, start..<start) }
    }

    private mutating func endParagraph() {
        guard let current = paragraph else { return }
        paragraph = nil
        let range = current.start..<builder.rawLength
        if let level = current.headingLevel { addRun(.heading(level: level), range: range) }
        if current.isThematicBreak {
            addRun(.alignment(.center), range: range)
            addRun(.noIndent, range: range)
        }
        if current.isCode { addRun(.noIndent, range: range) }
        if current.isHeaderRow { mark(.strong, range) }
        for identity in current.blocks {
            if let block = blocks[identity] { blocks[identity]?.range = block.range.lowerBound..<range.upperBound }
        }
        builder.breakParagraph()
    }

    // MARK: Inline

    private mutating func appendInline(_ text: String, run: AttributedString.Runs.Run) {
        let inline = run.inlinePresentationIntent ?? []
        if inline.contains(.inlineHTML) {
            if text.range(of: #"^<br\b[^>]*>$"#, options: [.regularExpression, .caseInsensitive]) != nil {
                builder.breakParagraph()
            }
            return
        }
        if inline.contains(.blockHTML) {
            appendText(Self.textOfHTML(text), kinds: [])
            return
        }
        if let image = run.imageURL {
            if image.scheme?.lowercased() == "data", let name = embedded.register(image.absoluteString) {
                let alt = mayHoldReference(text) ? NoteMarker.removingReferences(from: text, where: isNote) : text
                builder.appendAttachment(resourceName: name, altText: alt)
            }
            return
        }
        if inline.contains(.lineBreak) {
            builder.breakParagraph()
            return
        }
        var kinds: [ChapterContent.StyleRun.Kind] = []
        if inline.contains(.emphasized) { kinds.append(.emphasis) }
        if inline.contains(.stronglyEmphasized) { kinds.append(.strong) }
        if inline.contains(.strikethrough) { kinds.append(.strikethrough) }
        appendText(inline.contains(.softBreak) ? " " : text, kinds: kinds)
    }

    /// The text may hold a reference to one of the notes.
    private func mayHoldReference(_ text: String) -> Bool {
        (noteCount > 0 || !noteNumbers.isEmpty) && NoteMarker.mayHoldReference(text)
    }

    /// A marker's key names one of the notes.
    private func isNote(_ key: Int) -> Bool {
        noteNumbers[key] != nil || (key >= 1 && key <= noteCount)
    }

    /// Text with `kinds` over it; a footnote reference in it as "[n]", raised.
    private mutating func appendText(_ text: String, kinds: [ChapterContent.StyleRun.Kind]) {
        guard mayHoldReference(text) else {
            let start = builder.rawLength
            builder.append(text)
            for kind in kinds { mark(kind, start..<builder.rawLength) }
            return
        }
        for piece in NoteMarker.pieces(of: text, where: isNote) {
            switch piece {
            case .text(let text):
                let start = builder.rawLength
                builder.append(text)
                for kind in kinds { mark(kind, start..<builder.rawLength) }
            case .reference(let key):
                let number = noteNumbers[key] ?? noteNumbers.count + 1
                noteNumbers[key] = number
                let range = noteReferences.append(number, to: &builder)
                for kind in kinds + [.superscript] { mark(kind, range) }
            }
        }
    }

    /// The text of an HTML block, as a browser shows it: comments, scripts and styles
    /// dropped; a line break for `<br>` and at the start and end of a block element; the
    /// source's own line breaks and other white space a space (but inside `<pre>`); other
    /// tags taken out; the common character references read.
    static func textOfHTML(_ html: String) -> String {
        var text = html
        for pattern in [#"<!--[\s\S]*?(-->|$)"#, #"<(script|style)\b[\s\S]*?(</\1\s*>|$)"#] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        text = collapsingWhiteSpace(text)
        text = text.replacingOccurrences(of: blockBoundaryPattern, with: "\n", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: #"<[^>]*>?"#, with: "", options: .regularExpression)
        for (reference, character) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " "), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: reference, with: character)
        }
        return text
    }

    /// `<br>`, and the tags that open or close a block element.
    private static let blockBoundaryPattern = #"<br\b[^>]*>|</?(?:p|div|h[1-6]|li|ul|ol|dl|dt|dd|blockquote|pre|table|thead|tbody|tfoot|tr|td|th|caption|hr|section|article|aside|header|footer|nav|main|figure|figcaption|address|center|details|summary)\b[^>]*>"#

    /// White space runs, line breaks included, as one space, except inside `<pre>`.
    private static func collapsingWhiteSpace(_ html: String) -> String {
        let source = html as NSString
        var result = ""
        var location = 0
        func collapse(upTo end: Int) {
            let range = NSRange(location: location, length: end - location)
            result += source.substring(with: range).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        }
        if let pre = try? NSRegularExpression(pattern: #"<pre\b[\s\S]*?(?:</pre\s*>|$)"#, options: .caseInsensitive) {
            for match in pre.matches(in: html, range: NSRange(location: 0, length: source.length)) {
                collapse(upTo: match.range.location)
                result += source.substring(with: match.range)
                location = NSMaxRange(match.range)
            }
        }
        collapse(upTo: source.length)
        return result
    }
}
