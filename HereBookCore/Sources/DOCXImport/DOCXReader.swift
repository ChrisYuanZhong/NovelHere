import CoreModel
import EPUBImport
import Foundation

/// A footnote or an endnote, by its id in its part.
enum DOCXNoteKey: Hashable, Sendable {
    case footnote(String)
    case endnote(String)
}

/// How a paragraph is set, as far as the reader is concerned.
struct ParagraphFormat: Sendable {
    enum Heading: Sendable, Equatable {
        /// The built-in Title style (or one based on it).
        case title
        /// Outline level 0...8 (Heading 1 ... Heading 9).
        case outline(Int)
    }

    /// Center or trailing; leading and justified text follows the reader's setting.
    var alignment: ChapterContent.StyleRun.ParagraphAlignment?
    var isIndented: Bool
    /// `.block(.quote ...)` or `.block(.box ...)`.
    var block: ChapterContent.StyleRun.Kind?
    var heading: Heading?
    /// The paragraph style's own run look: a heading's runs are compared with it, since the
    /// reader sets headings in its own style.
    var styleRun: RunStyle
}

/// One paragraph of output: a Word paragraph, or the part of one between line breaks.
struct DOCXBlock: Sendable {
    enum Inline: Sendable {
        case text(String, RunStyle)
        case image(resource: String, alt: String?, RunStyle)
        /// A reference to a note; `custom` when the document types its own mark after it.
        case noteReference(DOCXNoteKey, custom: Bool, RunStyle)
        /// Where a note's own number goes, inside the note.
        case noteMark(RunStyle)
    }

    var inlines: [Inline] = []
    /// Index of the Word paragraph it came from: the pieces of one heading make one title.
    var paragraph: Int
    var format: ParagraphFormat
    /// It follows a line break inside its paragraph: Word starts such a line at the
    /// paragraph's left edge, without the first-line indent.
    var isContinuation = false

    /// The text, without images and note marks.
    var plainText: String {
        var text = ""
        for case .text(let piece, _) in inlines { text += piece }
        return text
    }

    var hasContent: Bool {
        inlines.contains { inline in
            switch inline {
            case .text(let text, _): !text.allSatisfy(\.isWhitespace)
            case .image: true
            case .noteReference, .noteMark: false
            }
        }
    }
}

/// Reads WordprocessingML block content (a body, a note, a text box) into `DOCXBlock`s.
///
/// What is read: paragraphs and their runs, hyperlinks, smart tags, content controls,
/// inserted and moved-to text, field results, tables (each cell's paragraphs in order),
/// text boxes (after the paragraph that anchors them, once: of `mc:AlternateContent` only
/// the first choice is read) and pictures (DrawingML `a:blip` and VML `v:imagedata`).
/// What is not: deleted and moved-from text, hidden text (`w:vanish`), field instructions,
/// comments, and embedded chunks of other formats (`w:altChunk`). A paragraph whose mark is
/// deleted (a tracked change not yet accepted) runs on into the next paragraph and takes no
/// list number, as Word shows the document without markup.
///
/// The tree is walked with an explicit stack, so no nesting can exhaust the thread's stack.
struct DOCXReader {
    /// Picture formats the reader cannot draw (Windows metafiles) are left out.
    static let unsupportedImageExtensions: Set<String> = ["emf", "wmf", "emz", "wmz"]
    /// Fields nested deeper than this are counted but not tracked.
    static let maxFieldDepth = 64

    private let styles: DOCXStyles
    private var numbering: DOCXNumbering
    /// Relationship id -> picture entry name.
    private let pictures: [String: String]
    private var paragraphStyles: [String: DOCXStyles.ParagraphStyle] = [:]

    private(set) var blocks: [DOCXBlock] = []
    private var paragraphCount = 0
    private var open: OpenParagraph?
    /// A paragraph whose mark is deleted, waiting to run on into the next one.
    private var joining: OpenParagraph?
    /// Open fields, innermost last: true once past their instructions (`separate`).
    private var fields: [Bool] = []
    private var fieldsInInstructions = 0
    private var untrackedFields = 0

    private struct OpenParagraph {
        var format: ParagraphFormat
        var runBase: RunProperties
        var label: String?
        var index: Int
        /// Its mark is a tracked deletion: it joins the next paragraph.
        var isMarkDeleted = false
        var inlines: [DOCXBlock.Inline] = []
        var pieces: [DOCXBlock] = []
        /// Text boxes and tables met inside the paragraph, read after it.
        var deferred: [LXNode] = []

        /// The text since the last line break, as a block.
        var currentPiece: DOCXBlock {
            DOCXBlock(inlines: inlines, paragraph: index, format: format, isContinuation: !pieces.isEmpty)
        }
    }

    private enum Step {
        case block(LXNode)
        case inline(LXNode)
        case runContent(LXNode, RunStyle)
        case endParagraph
    }

    /// Elements that hold properties or removed content, never text to read.
    private static let skipped: Set<String> = [
        "ppr", "rpr", "sectpr", "tblpr", "tblgrid", "trpr", "tcpr", "sdtpr", "sdtendpr", "tblprex", "del", "movefrom",
        "altchunk", "instrtext", "delinstrtext", "deltext", "commentreference", "annotationref", "bookmarkstart",
        "bookmarkend", "prooferr", "permstart", "permend", "fldsimplepr",
    ]

    /// - Parameter pictures: the part's pictures by relationship id (`pictures(in:)`), worked
    ///   out once per part rather than once per note.
    init(styles: DOCXStyles, numbering: DOCXNumbering, pictures: [String: String]) {
        self.styles = styles
        self.numbering = numbering
        self.pictures = pictures
    }

    /// Relationship id -> picture entry name, for the pictures the reader can draw.
    static func pictures(in relationships: [DOCXPackage.Relationship]) -> [String: String] {
        var pictures: [String: String] = [:]
        for relationship in relationships {
            guard let entry = relationship.entryName, pictures[relationship.id] == nil else { continue }
            let pathExtension = (entry as NSString).pathExtension.lowercased()
            if !unsupportedImageExtensions.contains(pathExtension) { pictures[relationship.id] = entry }
        }
        return pictures
    }

    /// Reads the block content of `container`, appending to `blocks`.
    mutating func read(_ container: LXNode) {
        var stack: [Step] = []
        push(container.children, as: Step.block, onto: &stack)
        while let step = stack.popLast() {
            switch step {
            case .block(let node): readBlock(node, stack: &stack)
            case .inline(let node): readInline(node, stack: &stack)
            case .runContent(let node, let style): readRunContent(node, style: style, stack: &stack)
            case .endParagraph: endParagraph(stack: &stack)
            }
        }
        // A paragraph left open by a broken tree still counts.
        if open != nil { endParagraph(stack: &stack) }
        // So does one whose mark is deleted with no paragraph after it.
        flushJoining()
    }

    private func push(_ nodes: LXNodeSequence, as step: (LXNode) -> Step, onto stack: inout [Step]) {
        let start = stack.count
        for node in nodes where node.isElement && !Self.skipped.contains(node.name) {
            stack.append(step(node))
        }
        stack[start...].reverse()
    }

    // MARK: Blocks

    private mutating func readBlock(_ node: LXNode, stack: inout [Step]) {
        switch node.name {
        case "p":
            openParagraph(node)
            stack.append(.endParagraph)
            push(node.children, as: Step.inline, onto: &stack)
        case "alternatecontent":
            if let branch = DOCXMarkup.chosenBranch(of: node) { push(branch.children, as: Step.block, onto: &stack) }
        default:
            // A table ends a paragraph waiting to join the next: Word keeps the mark before one.
            if node.name == "tbl" { flushJoining() }
            // Tables, rows, cells, content controls, custom XML, inserted text, text boxes.
            push(node.children, as: Step.block, onto: &stack)
        }
    }

    private mutating func openParagraph(_ node: LXNode) {
        let pPr = node.child(named: "ppr")
        let direct = ParagraphProperties(pPr)
        let style = paragraphStyle(direct.styleID)
        var properties = direct.merged(over: style.paragraph)
        // A list level's indentation (its hanging indent) comes between the paragraph style
        // and the paragraph's own properties.
        if let list = properties.numberingID,
           let indentation = numbering.indentation(list: list, level: properties.numberingLevel ?? 0) {
            properties = direct.merged(over: indentation.merged(over: style.paragraph))
        }

        var heading: ParagraphFormat.Heading?
        if style.isTitle {
            heading = .title
        } else if let level = properties.outlineLevel {
            heading = level < 9 ? .outline(level) : nil
        } else if let level = style.headingNameLevel {
            heading = .outline(level)
        }

        let alignment: ChapterContent.StyleRun.ParagraphAlignment? = switch properties.justification {
        case "center": .center
        case "right", "end": .trailing
        default: nil
        }

        var block: ChapterContent.StyleRun.Kind?
        let left = properties.leftBorder.flatMap { $0.isVisible ? $0 : nil }
        if style.isQuote || (left != nil && (properties.leftIndent ?? 0) >= 360) {
            block = .block(.quote, accent: left?.color.map(ReaderColor.init(hex:)))
        } else {
            let sides = [properties.leftBorder, properties.topBorder, properties.rightBorder, properties.bottomBorder]
            let framed = sides.allSatisfy { $0?.isVisible == true }
            if framed || properties.shaded == true {
                let color = framed ? sides.lazy.compactMap { $0?.color }.first : nil
                block = .block(.box, accent: color.map(ReaderColor.init(hex:)))
            }
        }

        // A paragraph whose mark is deleted is no paragraph of its own once the change is
        // accepted: it takes no number, and its text starts the next paragraph.
        let markRun = pPr?.child(named: "rpr")
        let isMarkDeleted = markRun?.child(named: "del") != nil || markRun?.child(named: "movefrom") != nil
        let label = isMarkDeleted
            ? nil : properties.numberingID.flatMap { numbering.nextLabel(list: $0, level: properties.numberingLevel ?? 0) }
        let format = ParagraphFormat(
            alignment: alignment, isIndented: properties.isIndented, block: block, heading: heading,
            styleRun: style.run.resolved)
        var paragraph = OpenParagraph(format: format, runBase: style.run, label: label, index: paragraphCount)
        paragraph.isMarkDeleted = isMarkDeleted
        if let joining {
            self.joining = nil
            paragraph.pieces = joining.pieces
            paragraph.inlines = joining.inlines
        }
        open = paragraph
        paragraphCount += 1
    }

    private mutating func paragraphStyle(_ id: String?) -> DOCXStyles.ParagraphStyle {
        let key = id ?? ""
        if let cached = paragraphStyles[key] { return cached }
        let style = styles.paragraphStyle(id)
        paragraphStyles[key] = style
        return style
    }

    private mutating func endParagraph(stack: inout [Step]) {
        guard let paragraph = open else { return }
        open = nil
        // What a paragraph anchors is read after it, so one that anchors something is not
        // joined to the next.
        if paragraph.isMarkDeleted, paragraph.deferred.isEmpty {
            joining = paragraph
            return
        }
        emit(paragraph)
        // What the paragraph anchors comes after it.
        let start = stack.count
        for node in paragraph.deferred {
            if node.name == "txbxcontent" {
                for child in node.children where child.isElement { stack.append(.block(child)) }
            } else {
                stack.append(.block(node))
            }
        }
        stack[start...].reverse()
    }

    /// Appends a finished paragraph's blocks: its pieces between line breaks, in its own
    /// format (pieces joined from a paragraph whose mark was deleted take this one's).
    private mutating func emit(_ paragraph: OpenParagraph) {
        var pieces = paragraph.pieces
        pieces.append(paragraph.currentPiece)
        pieces = pieces.filter { !$0.inlines.isEmpty }
        for index in pieces.indices {
            pieces[index].paragraph = paragraph.index
            pieces[index].format = paragraph.format
        }
        guard var first = pieces.first else { return }
        if let label = paragraph.label, pieces.contains(where: \.hasContent) {
            first.inlines.insert(.text(label, paragraph.runBase.resolved), at: 0)
        }
        blocks.append(first)
        blocks.append(contentsOf: pieces.dropFirst())
    }

    /// A paragraph waiting to join the next, with none coming: it stands alone.
    private mutating func flushJoining() {
        guard let paragraph = joining else { return }
        joining = nil
        emit(paragraph)
    }

    // MARK: Inline content

    private mutating func readInline(_ node: LXNode, stack: inout [Step]) {
        guard open != nil else {
            readBlock(node, stack: &stack)
            return
        }
        switch node.name {
        case "r":
            readRun(node, stack: &stack)
        case "alternatecontent":
            if let branch = DOCXMarkup.chosenBranch(of: node) { push(branch.children, as: Step.inline, onto: &stack) }
        case "p":
            // A paragraph inside a paragraph (only in broken files): a line break.
            breakLine()
            push(node.children, as: Step.inline, onto: &stack)
        case "tbl", "txbxcontent":
            open?.deferred.append(node)
        case "t":
            // Text outside a run (math, sloppy writers).
            if fieldsInInstructions == 0 { appendText(node.textContent, style: open?.runBase.resolved ?? RunStyle()) }
        default:
            // Hyperlinks, smart tags, content controls, custom XML, inserted text, simple
            // fields (their result), bidirectional embeddings, math.
            push(node.children, as: Step.inline, onto: &stack)
        }
    }

    private mutating func readRun(_ node: LXNode, stack: inout [Step]) {
        guard let base = open?.runBase else { return }
        let direct = RunProperties(node.child(named: "rpr"))
        let character = styles.characterRun(node.child(named: "rpr")?.childValue("rstyle"))
        let style = direct.merged(over: character.toggled(over: base)).resolved
        if style.hidden {
            // Hidden text is dropped, but a field it opens or closes still counts.
            for child in node.children where child.isElement && child.name == "fldchar" { field(child) }
            return
        }
        let start = stack.count
        for child in node.children where child.isElement && child.name != "rpr" {
            stack.append(.runContent(child, style))
        }
        stack[start...].reverse()
    }

    private mutating func readRunContent(_ node: LXNode, style: RunStyle, stack: inout [Step]) {
        if node.name == "fldchar" {
            field(node)
            return
        }
        guard fieldsInInstructions == 0 else { return }
        switch node.name {
        case "t":
            appendText(node.textContent, style: style)
        case "tab", "ptab":
            appendText(" ", style: style)
        case "br", "cr":
            breakLine()
        case "nobreakhyphen":
            appendText("\u{2011}", style: style)
        case "drawing":
            var alt: String?
            for found in DOCXMarkup.descendants(of: node, named: ["docpr", "blip", "txbxcontent"]) {
                switch found.name {
                case "docpr":
                    alt = [found.attribute("descr"), found.attribute("title")].compactMap { $0 }.first { !$0.isEmpty }
                case "blip":
                    appendPicture(found.relationshipAttribute("embed"), alt: alt, style: style)
                default:
                    open?.deferred.append(found)
                }
            }
        case "pict", "object":
            for found in DOCXMarkup.descendants(of: node, named: ["imagedata", "txbxcontent"]) {
                if found.name == "imagedata" {
                    let alt = found.attribute("title", prefix: "o").flatMap { $0.isEmpty ? nil : $0 }
                    appendPicture(found.relationshipAttribute("id"), alt: alt, style: style)
                } else {
                    open?.deferred.append(found)
                }
            }
        case "footnotereference", "endnotereference":
            guard let id = node.wordAttribute("id") else { return }
            let custom = ["1", "true", "on"].contains(node.wordAttribute("customMarkFollows")?.lowercased() ?? "")
            let key: DOCXNoteKey = node.name == "footnotereference" ? .footnote(id) : .endnote(id)
            open?.inlines.append(.noteReference(key, custom: custom, style))
        case "footnoteref", "endnoteref":
            open?.inlines.append(.noteMark(style))
        case "alternatecontent":
            guard let branch = DOCXMarkup.chosenBranch(of: node) else { return }
            let start = stack.count
            for child in branch.children where child.isElement { stack.append(.runContent(child, style)) }
            stack[start...].reverse()
        case "ruby":
            // The base text; the reading above it is left out, as in EPUB.
            if let base = node.child(named: "rubybase") { push(base.children, as: Step.inline, onto: &stack) }
        default:
            // Symbols in symbol fonts, soft hyphens, page numbers and dates Word fills in.
            return
        }
    }

    /// Complex fields: `begin`, instructions, `separate`, the result, `end`. Only the result
    /// is text; a field never separated has none.
    private mutating func field(_ node: LXNode) {
        switch node.wordAttribute("fldCharType")?.lowercased() {
        case "begin":
            if fields.count < Self.maxFieldDepth {
                fields.append(false)
                fieldsInInstructions += 1
            } else {
                untrackedFields += 1
            }
        case "separate":
            if untrackedFields == 0, let last = fields.indices.last, !fields[last] {
                fields[last] = true
                fieldsInInstructions -= 1
            }
        case "end":
            if untrackedFields > 0 {
                untrackedFields -= 1
            } else if let last = fields.popLast(), !last {
                fieldsInInstructions -= 1
            }
        default:
            break
        }
    }

    private mutating func appendText(_ text: String, style: RunStyle) {
        guard !text.isEmpty, open != nil else { return }
        var clean = text
        // Paragraphs are elements here; a line break in text is a space.
        if clean.unicodeScalars.contains(where: Self.isLineBreak) {
            clean = String(String.UnicodeScalarView(clean.unicodeScalars.map { Self.isLineBreak($0) ? " " : $0 }))
        }
        open?.inlines.append(.text(clean, style))
    }

    private static func isLineBreak(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029: true
        default: false
        }
    }

    private mutating func appendPicture(_ id: String?, alt: String?, style: RunStyle) {
        guard let id, let entry = pictures[id] else { return }
        open?.inlines.append(.image(resource: entry, alt: alt, style))
    }

    /// A line break inside a paragraph: the text after it is a paragraph of its own.
    private mutating func breakLine() {
        guard var paragraph = open else { return }
        open = nil
        paragraph.pieces.append(paragraph.currentPiece)
        paragraph.inlines = []
        open = paragraph
    }
}
