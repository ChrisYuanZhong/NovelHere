import Foundation
import CoreModel

/// One content document converted to the internal model, plus what only the importer needs.
struct ConvertedDocument: Sendable {
    var text = ""
    var styleRuns: [ChapterContent.StyleRun] = []
    var attachments: [ChapterContent.Attachment] = []
    /// Element id -> UTF-16 offset in `text` of the first character at or after the element.
    var anchors: [String: Int] = [:]
    /// Footnote reference markers, as UTF-16 ranges in `text`.
    var noteReferences: [Range<Int>] = []
    /// Text of the first heading (or its `title` attribute if the heading is empty).
    var headingTitle: String?
    /// `<head><title>`.
    var documentTitle: String?
    /// `epub:type` tokens on `<body>` and on the wrappers that open before any content.
    var leadingTypes: Set<String> = []
}

/// Converts an XHTML content document into normalized text, style runs and attachments.
///
/// The document is flattened into a raw string in which every block boundary and `<br>` is a
/// "\n" and source line breaks are spaces. All offsets are recorded against that raw string and
/// carried over to the normalized text with `TextNormalizer.normalizeWithOffsets`.
struct ContentConverter {
    /// Resolves an href in the document to an archive entry name; nil if there is no such entry.
    let resolveResource: (String) -> String?

    /// UTF-16 units of entity text (from the document's own DTD) one document may add.
    static let entityTextBudget = 65_536
    private var entityBudget = ContentConverter.entityTextBudget

    private var raw = String.UnicodeScalarView()
    private var rawLength = 0
    private var endsWithBreak = true
    /// Set once anything other than whitespace has been emitted.
    private var hasContent = false

    private var runs: [(range: Range<Int>, kind: ChapterContent.StyleRun.Kind)] = []
    private var images: [(offset: Int, resource: String, alt: String?)] = []
    private var anchors: [(id: String, offset: Int)] = []
    private var notes: [Range<Int>] = []
    private var headings: [(range: Range<Int>, titleAttribute: String?)] = []
    private var leadingTypes: Set<String> = []

    private var headingDepth = 0
    private var emphasisDepth = 0
    private var strongDepth = 0
    private var noteDepth = 0
    private var linkDepth = 0
    private var preformattedDepth = 0

    init(resolveResource: @escaping (String) -> String?) {
        self.resolveResource = resolveResource
    }

    /// Returns nil only if neither parser can produce a document.
    ///
    /// The XML parser goes first and its result is final when the document is well-formed.
    /// The HTML parser is consulted when the XML tree has no body, and also when the XML parser
    /// had to recover from an error: recovery can silently stop early, so whichever parser
    /// yields more text wins, undecodable characters counting against it (the XML result on a
    /// tie).
    static func convert(_ data: Data, resolveResource: @escaping (String) -> String?) -> ConvertedDocument? {
        let data = transcodingUndeclaredLegacyText(data)
        func convert(root: LXNode, from start: LXNode) -> ConvertedDocument {
            var converter = ContentConverter(resolveResource: resolveResource)
            converter.walk(start, depth: 0)
            var document = converter.finish()
            if let title = root.child(named: "head")?.child(named: "title")?.textContent {
                let line = TextNormalizer.normalizeLine(title)
                document.documentTitle = line.isEmpty ? nil : line
            }
            return document
        }

        let xml = LXDocument.parseXML(data)
        let xmlRoot = xml?.root
        var best: ConvertedDocument?
        if let xml, let root = xmlRoot, let body = findBody(root) {
            best = convert(root: root, from: body)
            if xml.isWellFormed { return best }
        }
        if let root = LXDocument.parseHTML(data)?.root {
            let html = convert(root: root, from: findBody(root) ?? root)
            // Length, with undecodable characters counted against it: wrongly decoded text is
            // long and full of them, while one damaged byte must not cost the rest of a chapter.
            func quality(_ document: ConvertedDocument) -> Int {
                document.text.utf16.count - 4 * document.text.unicodeScalars.count { $0 == "\u{FFFD}" }
            }
            if best.map({ quality(html) > quality($0) }) ?? true {
                best = html
            }
        }
        return best ?? xmlRoot.map { convert(root: $0, from: $0) }
    }

    // MARK: Undeclared encodings

    private static func encoding(_ encoding: CFStringEncodings) -> String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(encoding.rawValue)))
    }

    /// Makes sure the parsers get bytes they will read correctly.
    ///
    /// - Older Chinese books are GBK or Big5 and say so only in `<meta ... charset=...>`, or
    ///   nowhere, while the XML parser reads a document without an encoding declaration as
    ///   UTF-8. Such bytes are turned into UTF-8 here.
    /// - UTF-8 with a damaged byte is repaired (U+FFFD in its place); the XML parser would
    ///   otherwise read everything after it as Latin-1.
    ///
    /// Valid UTF-8, UTF-16/32 and documents whose XML declaration names another encoding are
    /// returned untouched.
    static func transcodingUndeclaredLegacyText(_ data: Data) -> Data {
        let head = data.prefix(4)
        if head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0xFE, 0xFF]) || head.contains(0) { return data }
        if String(data: data, encoding: .utf8) != nil { return data }
        let start = String(decoding: data.prefix(4096), as: UTF8.self)
        if let declaration = start.range(of: #"^\s*<\?xml[^>]*\bencoding\s*=\s*["'][^"']*"#, options: .regularExpression),
           !start[declaration].lowercased().hasSuffix("utf-8"), !start[declaration].lowercased().hasSuffix("utf8") {
            return data
        }
        // UTF-8 with a few damaged bytes stays UTF-8: read as GBK it would be all wrong.
        let lossy = String(decoding: data, as: UTF8.self)
        var nonASCII = 0, damaged = 0
        for scalar in lossy.unicodeScalars where scalar.value >= 0x80 {
            nonASCII += 1
            if scalar == "\u{FFFD}" { damaged += 1 }
        }
        if damaged * 20 <= nonASCII - damaged { return Data(lossy.utf8) }

        let gb18030 = encoding(.GB_18030_2000)
        var declared: String.Encoding?
        if let match = start.range(of: #"<meta\b[^>]*\bcharset\s*=\s*["']?\s*[A-Za-z0-9_.:\-]+"#, options: [.regularExpression, .caseInsensitive]) {
            let name = String(start[match].split(whereSeparator: { "=\"' ".contains($0) }).last ?? "").lowercased()
            if ["gb2312", "gbk", "gb18030", "x-gbk", "cp936", "gb_2312-80"].contains(name) {
                declared = gb18030   // a superset of the other two, which real files overflow
            } else if name != "utf-8", name != "utf8" {
                let known = CFStringConvertIANACharSetNameToEncoding(name as CFString)
                if known != kCFStringEncodingInvalidId {
                    declared = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(known))
                }
            }
        }
        for candidate in [declared, gb18030, encoding(.big5)].compactMap({ $0 }) {
            if let text = String(data: data, encoding: candidate) { return Data(text.utf8) }
        }
        // Damaged bytes in the declared encoding: keep what can be read.
        if let declared {
            var converted: NSString?
            let found = NSString.stringEncoding(
                for: data,
                encodingOptions: [.suggestedEncodingsKey: [declared.rawValue], .useOnlySuggestedEncodingsKey: true, .allowLossyKey: true],
                convertedString: &converted, usedLossyConversion: nil)
            if found != 0, let converted { return Data((converted as String).utf8) }
        }
        return data
    }

    private static func findBody(_ root: LXNode) -> LXNode? {
        root.name == "body" ? root : root.child(named: "body") ?? root.firstDescendant(named: "body")
    }

    // MARK: Tree walk

    private enum Role {
        case skip, block, heading(Int), emphasis, strong, lineBreak, image, svg, link, superscript, preformatted, inline
    }

    private static func role(of name: String) -> Role {
        switch name {
        case "script", "style", "head", "template", "rt", "rp", "title":
            return .skip
        case "h1", "h2", "h3", "h4", "h5", "h6":
            return .heading(Int(name.dropFirst())!)
        case "p", "div", "li", "blockquote", "section", "article", "aside", "header", "footer", "nav", "main",
             "body", "figure", "figcaption", "ul", "ol", "dl", "dt", "dd", "table", "caption", "thead", "tbody",
             "tfoot", "tr", "td", "th", "hr", "address", "center", "form", "fieldset", "details", "summary":
            return .block
        case "pre":
            return .preformatted
        case "em", "i":
            return .emphasis
        case "strong", "b":
            return .strong
        case "br":
            return .lineBreak
        case "img":
            return .image
        case "svg":
            return .svg
        case "a":
            return .link
        case "sup":
            return .superscript
        default:
            return .inline
        }
    }

    private mutating func walk(_ node: LXNode, depth: Int) {
        switch node.kind {
        case .text:
            appendText(node.text)
        case .element where depth < LXNode.maxDepth:
            visitElement(node, depth: depth)
        case .entityReference:
            // A name the book defines for a piece of text (a character's name, say). Dropping
            // it would lose words on screen and in audio.
            if let text = node.internalEntityText, text.utf16.count <= entityBudget {
                entityBudget -= text.utf16.count
                appendText(text)
            }
        default:
            break
        }
    }

    private mutating func visitChildren(of node: LXNode, depth: Int) {
        for child in node.children {
            walk(child, depth: depth + 1)
        }
    }

    private mutating func visitElement(_ node: LXNode, depth: Int) {
        let role = Self.role(of: node.name)
        switch role {
        case .skip:
            recordAnchor(node)

        case .block, .preformatted:
            breakBlock()
            recordAnchor(node)
            if !hasContent { leadingTypes.formUnion(TOCParser.epubTypes(of: node)) }
            if case .preformatted = role { preformattedDepth += 1 }
            visitChildren(of: node, depth: depth)
            if case .preformatted = role { preformattedDepth -= 1 }
            breakBlock()

        case .heading(let level):
            breakBlock()
            recordAnchor(node)
            let start = rawLength
            headingDepth += 1
            visitChildren(of: node, depth: depth)
            headingDepth -= 1
            if headingDepth == 0 {
                runs.append((start..<rawLength, .heading(level: level)))
                headings.append((start..<rawLength, node.attribute("title")))
            }
            breakBlock()

        case .emphasis:
            recordAnchor(node)
            let start = rawLength
            emphasisDepth += 1
            visitChildren(of: node, depth: depth)
            emphasisDepth -= 1
            if emphasisDepth == 0 { runs.append((start..<rawLength, .emphasis)) }

        case .strong:
            recordAnchor(node)
            let start = rawLength
            strongDepth += 1
            visitChildren(of: node, depth: depth)
            strongDepth -= 1
            if strongDepth == 0 { runs.append((start..<rawLength, .strong)) }

        // <br> and <img> are empty in valid documents; a recovered parse of unclosed tags can
        // leave the following content inside them, so their children are still visited.
        case .lineBreak:
            recordAnchor(node)
            append("\n")
            visitChildren(of: node, depth: depth)

        case .image:
            recordAnchor(node)
            appendImage(href: node.attribute("src"), alt: node.attribute("alt"))
            visitChildren(of: node, depth: depth)

        case .svg:
            // Only the bitmap images inside an SVG wrapper are kept (the usual cover page markup).
            breakBlock()
            recordAnchor(node)
            for image in node.descendants(named: "image") {
                appendImage(href: image.attribute("href", prefix: "xlink") ?? image.attribute("href"), alt: nil)
                breakBlock()
            }

        case .link:
            recordAnchor(node)
            let isLink = node.attribute("href") != nil
            let isNote = isLink && Self.isNoteReference(node)
            if isLink { linkDepth += 1 }
            visitNote(node, depth: depth, isNote: isNote)
            if isLink { linkDepth -= 1 }

        case .superscript:
            recordAnchor(node)
            // A superscript link, written as <sup><a/></sup> or <a><sup/></a>, is a footnote marker.
            let isNote = linkDepth > 0 || node.descendants(named: "a").contains { $0.attribute("href") != nil }
            visitNote(node, depth: depth, isNote: isNote)

        case .inline:
            recordAnchor(node)
            visitChildren(of: node, depth: depth)
        }
    }

    private mutating func visitNote(_ node: LXNode, depth: Int, isNote: Bool) {
        let start = rawLength
        if isNote { noteDepth += 1 }
        visitChildren(of: node, depth: depth)
        if isNote {
            noteDepth -= 1
            if noteDepth == 0 { notes.append(start..<rawLength) }
        }
    }

    private static func isNoteReference(_ link: LXNode) -> Bool {
        if TOCParser.epubTypes(of: link).contains("noteref") { return true }
        if link.tokens("role").contains("doc-noteref") { return true }
        // Class names used by common producers, e.g. "duokan-footnote".
        return link.tokens("class").contains { $0.contains("footnote") || $0.contains("noteref") }
    }

    // MARK: Raw text

    private mutating func append(_ scalar: Unicode.Scalar) {
        raw.append(scalar)
        rawLength += scalar.value > 0xFFFF ? 2 : 1
        endsWithBreak = scalar == "\n"
        if !hasContent, !scalar.properties.isWhitespace { hasContent = true }
    }

    private mutating func breakBlock() {
        if !endsWithBreak { append("\n") }
    }

    private mutating func appendText(_ text: String) {
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0A, 0x0B, 0x0C, 0x0D, 0x85:
                // Source line breaks are plain whitespace, except in <pre>.
                append(preformattedDepth > 0 ? "\n" : " ")
            case 0xFFFC:
                // Reserved for attachments.
                continue
            default:
                append(scalar)
            }
        }
    }

    private mutating func appendImage(href: String?, alt: String?) {
        guard let href, let resource = resolveResource(href) else { return }
        let altText = alt.map(TextNormalizer.normalizeLine).flatMap { $0.isEmpty ? nil : $0 }
        images.append((rawLength, resource, altText))
        append("\u{FFFC}")
    }

    private mutating func recordAnchor(_ node: LXNode) {
        if let id = node.attribute("id") ?? node.attribute("id", prefix: "xml"), !id.isEmpty {
            anchors.append((id, rawLength))
        }
        if node.name == "a", let name = node.attribute("name"), !name.isEmpty {
            anchors.append((name, rawLength))
        }
    }

    // MARK: Normalization

    private func finish() -> ConvertedDocument {
        let normalized = TextNormalizer.normalizeWithOffsets(String(raw))
        var document = ConvertedDocument(text: normalized.text, leadingTypes: leadingTypes)

        document.styleRuns = runs
            .map { ChapterContent.StyleRun(range: normalized.range(forSourceRange: $0.range), kind: $0.kind) }
            .filter { !$0.range.isEmpty }
            // By start; an enclosing run before the runs inside it.
            .sorted { a, b in
                a.range.lowerBound != b.range.lowerBound
                    ? a.range.lowerBound < b.range.lowerBound
                    : a.range.upperBound > b.range.upperBound
            }

        document.attachments = images.map {
            ChapterContent.Attachment(
                utf16Offset: normalized.offset(forSourceOffset: $0.offset),
                resourceName: $0.resource,
                altText: $0.alt
            )
        }

        for anchor in anchors where document.anchors[anchor.id] == nil {
            document.anchors[anchor.id] = normalized.offset(forSourceOffset: anchor.offset)
        }

        document.noteReferences = notes
            .map { normalized.range(forSourceRange: $0) }
            .filter { !$0.isEmpty }
            .sorted { $0.lowerBound < $1.lowerBound }

        for heading in headings {
            let range = normalized.range(forSourceRange: heading.range)
            var title = String(normalized.text.substring(utf16Range: range) ?? "")
            title.removeAll { $0 == ChapterContent.attachmentPlaceholder }
            title = TextNormalizer.normalizeLine(title)
            if title.isEmpty { title = TextNormalizer.normalizeLine(heading.titleAttribute ?? "") }
            if !title.isEmpty {
                document.headingTitle = title
                break
            }
        }
        return document
    }
}
