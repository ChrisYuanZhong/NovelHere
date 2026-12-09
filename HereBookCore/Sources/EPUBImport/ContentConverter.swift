import Foundation
import CoreModel

/// One content document converted to the internal model, plus what only the importer needs.
struct ConvertedDocument: Sendable {
    var text = ""
    var styleRuns: [ChapterContent.StyleRun] = []
    var attachments: [ChapterContent.Attachment] = []
    /// Element id -> UTF-16 offset in `text` of the first character at or after the element.
    var anchors: [String: Int] = [:]
    /// Text of the first heading (or its `title` attribute if the heading is empty).
    var headingTitle: String?
    /// `<head><title>`.
    var documentTitle: String?
    /// `epub:type` tokens on `<body>` and on the wrappers that open before any content.
    var leadingTypes: Set<String> = []
    /// UTF-16 length of the text outside `<nav>` elements, whitespace and attachments not
    /// counted: what a navigation document holds besides its contents list.
    var lengthOutsideNavigation = 0
}

/// Where a document's linked style sheets come from: the book, which parses each one once.
struct StylesheetSource {
    /// A `<link rel="stylesheet">` href in the document to the parsed sheet and its name.
    let linked: (_ href: String) -> (sheet: CSSStyleSheet, name: String)?
    /// An `@import` href in the sheet named `from` (nil: a `<style>` element of the document)
    /// to the parsed sheet and its name.
    let imported: (_ href: String, _ from: String?) -> (sheet: CSSStyleSheet, name: String)?
}

/// Converts an XHTML content document into normalized text, style runs and attachments.
///
/// The document is flattened into a raw string in which every block boundary and `<br>` is a
/// "\n" and source line breaks are spaces. All offsets are recorded against that raw string and
/// carried over to the normalized text with `TextNormalizer.normalizeWithOffsets`.
///
/// An item of an ordered list (`<ol>`) starts with its number, "2. ", as Markdown's do (the
/// list's `start`, `reversed` and `type`, "b. " or "ii. ", an item's `value`), except in a
/// `<nav>`, whose lists are contents, and except when the item's text starts with that
/// number itself ("2." or "2、", a list whose markers are hidden); an item whose first
/// content is a nested list starts with both numbers, "1. 1. ", as a browser shows them.
/// A thematic break (`<hr>`) is a paragraph of a centered "⸻", which no voice
/// reads. Both come from the elements alone, so the text is the same whatever the book's
/// styles say.
///
/// Headings, emphasis and strong come from the elements alone (`<h1>`...`<h6>`, `<em>` and
/// `<i>`, `<strong>` and `<b>`), as they did before the book's styles were read: the reader
/// draws them with Book Formatting off too, so no style sheet may add or remove them.
///
/// The book's formatting (decision 70) comes from the cascade of its style sheets, `<style>`
/// elements, `style` attributes and presentational HTML, followed element by element
/// (`BookStyleTracker`). It decides the other style runs only, the book's own bold and italic
/// among them (a weight or slant its styles give text no strong or emphasis element covers):
/// the text, the attachments, the anchors and the heading, emphasis and strong runs are the
/// same with or without it.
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
    private var headings: [(range: Range<Int>, titleAttribute: String?)] = []
    /// The "⸻" written for each `<hr>`.
    private var thematicBreaks: [Range<Int>] = []
    /// The lists open around the current place, innermost last: the next item's number, the
    /// step to the one after it and the numbering (`type`: "1", "a", "A", "i", "I") for an
    /// ordered list, nil for another.
    private var lists: [(next: Int, step: Int, type: String)?] = []
    /// The number of the list item just opened ("3. "), written before its first text or
    /// image; nil once written, and when the item has none. `label` is the innermost item's
    /// number alone ("3"), which the item's own text may already start with.
    private var pendingMarker: (text: String, label: String)?
    /// Start -> end of each number written: an element that opens the item (`<li><em>`)
    /// starts after it, so the number is never emphasis, strong or a heading's title.
    private var markers: [Int: Int] = [:]
    private var leadingTypes: Set<String> = []

    private var headingDepth = 0
    private var emphasisDepth = 0
    private var strongDepth = 0
    private var preformattedDepth = 0
    private var navigationDepth = 0
    private var lengthOutsideNavigation = 0

    private var styles: BookStyleTracker
    /// The style sheets ask where elements stand among their siblings.
    private let needsChildPositions: Bool
    /// Where the next element stands among its siblings, for `:first-child` and `:last-child`.
    private var childPosition = (first: true, last: true)

    init(resolveResource: @escaping (String) -> String?, cascade: CSSCascade = CSSCascade()) {
        self.resolveResource = resolveResource
        styles = BookStyleTracker(cascade: cascade)
        needsChildPositions = cascade.usesChildPositions
    }

    /// Returns nil only if neither parser can produce a document.
    ///
    /// For XHTML, the XML parser goes first and its result is final when the document is
    /// well-formed. The HTML parser is consulted when the XML tree has no body, and also when
    /// the XML parser had to recover from an error: recovery can silently stop early, so
    /// whichever parser yields more text wins, undecodable characters counting against it (the
    /// XML result on a tie). HTML that is never XHTML goes to the HTML parser alone.
    ///
    /// `stylesheets` gives the sheets the document links; without it only `<style>` elements,
    /// `style` attributes and presentational HTML style the text.
    static func convert(
        _ data: Data, resolveResource: @escaping (String) -> String?, stylesheets: StylesheetSource? = nil,
        syntax: HTMLSyntax = .xhtml
    ) -> ConvertedDocument? {
        let (data, declaredEncoding) = preparedForParsers(data)
        func convert(root: LXNode, from start: LXNode) -> ConvertedDocument {
            func walked(_ cascade: CSSCascade) -> ContentConverter {
                var converter = ContentConverter(resolveResource: resolveResource, cascade: cascade)
                converter.enterAncestors(of: start)
                converter.walk(start, depth: 0)
                return converter
            }
            var converter = walked(Self.cascade(of: root, body: start, stylesheets: stylesheets))
            if converter.styles.spentMatchBudget {
                // The sheets styled the elements before the budget ran out and none after:
                // the whole document goes without them rather than half styled. The text is
                // the same either way.
                converter = walked(CSSCascade())
            }
            var document = converter.finish()
            if let title = root.child(named: "head")?.child(named: "title")?.textContent {
                let line = TextNormalizer.normalizeLine(title)
                document.documentTitle = line.isEmpty ? nil : line
            }
            return document
        }

        let xml = syntax == .xhtml ? LXDocument.parseXML(data, encoding: declaredEncoding) : nil
        let xmlRoot = xml?.root
        var best: ConvertedDocument?
        if let xml, let root = xmlRoot, let body = findBody(root) {
            best = convert(root: root, from: body)
            if xml.isWellFormed { return best }
        }
        if let root = LXDocument.parseHTML(data, encoding: declaredEncoding)?.root {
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

    /// Makes sure the parsers get bytes they will read correctly.
    ///
    /// - Older Chinese books are GBK or Big5 and say so only in `<meta ... charset=...>`, or
    ///   nowhere, while the XML parser reads a document without an encoding declaration as
    ///   UTF-8. Such bytes are turned into UTF-8 here: in the encoding the meta element
    ///   names, else in GB18030 or Big5 as `TextEncodings.detectChinese` tells them apart
    ///   (every Big5 byte pair is also a GB18030 one, so whichever decodes first proves
    ///   nothing).
    /// - UTF-8 with a damaged byte is repaired (U+FFFD in its place); the XML parser would
    ///   otherwise read everything after it as Latin-1.
    ///
    /// Valid UTF-8, UTF-16/32 and documents whose XML declaration names another encoding are
    /// returned untouched.
    static func transcodingUndeclaredLegacyText(_ data: Data) -> Data {
        preparedForParsers(data).data
    }

    /// `transcodingUndeclaredLegacyText`, and for bytes left in the legacy encoding their XML
    /// declaration names, the name both parsers must read them in: the HTML parser ignores the
    /// declaration (it would read Latin-1), and the GB family is read as GB18030, the superset
    /// real files overflow (the XML parser refuses a gb2312 document with one GBK character).
    static func preparedForParsers(_ data: Data) -> (data: Data, encoding: String?) {
        let head = data.prefix(4)
        if head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0xFE, 0xFF]) || head.contains(0) { return (data, nil) }
        if String(data: data, encoding: .utf8) != nil { return (data, nil) }
        let start = String(decoding: data.prefix(4096), as: UTF8.self)
        if let declaration = start.range(of: #"^\s*<\?xml[^>]*\bencoding\s*=\s*["'][^"']*"#, options: .regularExpression),
           !start[declaration].lowercased().hasSuffix("utf-8"), !start[declaration].lowercased().hasSuffix("utf8") {
            let name = String(start[declaration].split(whereSeparator: { "=\"' ".contains($0) }).last ?? "")
            return (data, isGBFamily(name) ? "GB18030" : name)
        }
        // UTF-8 with a few damaged bytes stays UTF-8: read as GBK it would be all wrong.
        let lossy = String(decoding: data, as: UTF8.self)
        var nonASCII = 0, damaged = 0
        for scalar in lossy.unicodeScalars where scalar.value >= 0x80 {
            nonASCII += 1
            if scalar == "\u{FFFD}" { damaged += 1 }
        }
        if damaged * 20 <= nonASCII - damaged { return (Data(lossy.utf8), nil) }

        if let declared = metaCharset(in: start) {
            for candidate in [declared, TextEncodings.gb18030, TextEncodings.big5] {
                if let text = String(data: data, encoding: candidate) { return (Data(text.utf8), nil) }
            }
            // Damaged bytes in the declared encoding: keep what can be read.
            return (lossyText(data, in: declared).map { Data($0.utf8) } ?? data, nil)
        }
        // Nothing declared: Big5 first when the detector takes it for Big5, as plain Big5
        // where it can be (Big5-HKSCS reads some of its punctuation as other characters);
        // else GB18030 first. Bytes neither reads go to the parsers as they are.
        let candidates = TextEncodings.detectChinese(data) == TextEncodings.big5HKSCS
            ? [TextEncodings.big5, TextEncodings.big5HKSCS, TextEncodings.gb18030]
            : [TextEncodings.gb18030, TextEncodings.big5]
        for candidate in candidates {
            if let text = String(data: data, encoding: candidate) { return (Data(text.utf8), nil) }
        }
        return (data, nil)
    }

    /// The legacy encoding a `<meta ... charset=...>` in the document's start names; nil for
    /// none, UTF-8 or a name Foundation does not know.
    private static func metaCharset(in start: String) -> String.Encoding? {
        guard let match = start.range(
            of: #"<meta\b[^>]*\bcharset\s*=\s*["']?\s*[A-Za-z0-9_.:\-]+"#, options: [.regularExpression, .caseInsensitive])
        else { return nil }
        let name = String(start[match].split(whereSeparator: { "=\"' ".contains($0) }).last ?? "").lowercased()
        if isGBFamily(name) {
            return TextEncodings.gb18030   // a superset of the other two, which real files overflow
        }
        guard name != "utf-8", name != "utf8" else { return nil }
        return TextEncodings.encoding(ianaName: name)
    }

    private static func isGBFamily(_ name: String) -> Bool {
        ["gb2312", "gbk", "gb18030", "x-gbk", "cp936", "gb_2312-80"].contains(name.lowercased())
    }

    /// The text in `encoding` with damaged bytes replaced; nil when it cannot be read so.
    private static func lossyText(_ data: Data, in encoding: String.Encoding) -> String? {
        var converted: NSString?
        let found = NSString.stringEncoding(
            for: data,
            encodingOptions: [.suggestedEncodingsKey: [encoding.rawValue], .useOnlySuggestedEncodingsKey: true, .allowLossyKey: true],
            convertedString: &converted, usedLossyConversion: nil)
        return found != 0 ? converted as String? : nil
    }

    private static func findBody(_ root: LXNode) -> LXNode? {
        root.name == "body" ? root : root.child(named: "body") ?? root.firstDescendant(named: "body")
    }

    // MARK: Style sheets

    /// Most `<link>` and `<style>` elements read per document.
    static let maxStyleElements = 64

    /// The cascade of the document's `<link rel="stylesheet">` and `<style>` elements, in
    /// document order: those in `<head>`, then those that open `<body>` (as some converters
    /// write them) before its first other element.
    static func cascade(of root: LXNode, body: LXNode, stylesheets: StylesheetSource?) -> CSSCascade {
        var elements: [LXNode] = []
        func collect(_ node: LXNode, depth: Int) {
            for child in node.children where child.isElement && elements.count < maxStyleElements {
                switch child.name {
                case "link", "style": elements.append(child)
                default: if depth < 8 { collect(child, depth: depth + 1) }
                }
            }
        }
        if let head = root.child(named: "head") { collect(head, depth: 0) }
        if body.name == "body" {
            for child in body.children where child.isElement && elements.count < maxStyleElements {
                let name = child.name
                guard name == "link" || name == "style" else { break }
                elements.append(child)
            }
        }

        var cascade = CSSCascade()
        let imported: (String, String?) -> (CSSStyleSheet, String?)? = { href, from in
            stylesheets?.imported(href, from).map { ($0.sheet, $0.name) }
        }
        // Sheets are asked for (and parsed, unless the book's cache has them) only while the
        // document can still apply more: a document linking many large sheets costs no more
        // than its caps.
        for element in elements where !cascade.isSaturated {
            if let type = element.attribute("type")?.trimmingCharacters(in: .whitespaces).lowercased(),
               !type.isEmpty, type != "text/css" { continue }
            if let media = element.attribute("media"), !CSSStyleSheet.mediaMatches(CSSTokenizer.tokenize(media)[...]) {
                continue
            }
            if element.name == "link" {
                let relations = element.tokens("rel")
                guard relations.contains("stylesheet"), !relations.contains("alternate"),
                      let href = element.attribute("href"), let linked = stylesheets?.linked(href) else { continue }
                cascade.add(linked.sheet, name: linked.name, importedSheet: imported)
            } else {
                let text = element.textContent
                guard !text.isEmpty else { continue }
                cascade.add(CSSStyleSheet(text: text), name: nil, importedSheet: imported)
            }
        }
        return cascade
    }

    /// The elements above `start` (`<html>` above `<body>`), for selectors and inheritance.
    private mutating func enterAncestors(of start: LXNode) {
        var ancestors: [LXNode] = []
        var node = start.parentElement
        while let current = node, ancestors.count < LXNode.maxDepth {
            ancestors.append(current)
            node = current.parentElement
        }
        for ancestor in ancestors.reversed() {
            styles.enter(ancestor, name: ancestor.name, role: .block, at: 0)
        }
    }

    // MARK: Tree walk

    private enum Role {
        case skip, block, heading(Int), emphasis, strong, lineBreak, image, svg, preformatted, inline

        var styleRole: BookStyleTracker.Role {
            switch self {
            case .block, .preformatted: .block
            case .heading: .heading
            case .emphasis: .emphasis
            case .strong: .strong
            case .inline: .inline
            case .skip, .lineBreak, .image, .svg: .other
            }
        }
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

    /// Recursive with `walk` and `visitElement`, so its frame is kept small: nesting goes
    /// `LXNode.maxDepth` deep on threads with small stacks.
    private mutating func visitChildren(of node: LXNode, depth: Int) {
        let positions = needsChildPositions
        var sawElement = false
        var children = node.children
        while let child = children.next() {
            if positions, child.isElement {
                childPosition = (!sawElement, !Self.hasElement(in: children))
                sawElement = true
            }
            walk(child, depth: depth + 1)
        }
    }

    /// Whether the rest of a sibling sequence holds an element. Each call stops at the next
    /// element, so a parent's children are looked ahead over about once in all.
    @inline(never)
    private static func hasElement(in rest: LXNodeSequence) -> Bool {
        var rest = rest
        while let node = rest.next() {
            if node.isElement { return true }
        }
        return false
    }

    // Kept out of `visitElement`, whose frame is on the stack once per level of nesting.
    @inline(never)
    private mutating func enterStyle(_ node: LXNode, name: String, role: BookStyleTracker.Role) {
        let position = childPosition
        childPosition = (true, true)
        styles.enter(
            node, name: name, role: role, at: rawLength, afterSpace: rawEndsInSpace, isFirstChild: position.first,
            isLastChild: position.last)
    }

    @inline(never)
    private mutating func exitStyle() {
        styles.exit(at: rawLength, afterSpace: rawEndsInSpace)
    }

    /// The raw text so far is empty or ends in what the normalizer collapses (a space or a
    /// break).
    private var rawEndsInSpace: Bool {
        guard let last = raw.last else { return true }
        switch last.value {
        case 0x09...0x0D, 0x20, 0x85, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000: return true
        default: return false
        }
    }

    private mutating func visitElement(_ node: LXNode, depth: Int) {
        let name = node.name
        let role = Self.role(of: name)
        if case .skip = role {
            recordAnchor(node)
            return
        }
        enterStyle(node, name: name, role: role.styleRole)
        defer { exitStyle() }

        switch role {
        case .skip:
            break   // Handled above, before the element's style.

        case .block, .preformatted:
            breakBlock()
            recordAnchor(node)
            if !hasContent { leadingTypes.formUnion(TOCParser.epubTypes(of: node)) }
            if case .preformatted = role { preformattedDepth += 1 }
            if name == "nav" { navigationDepth += 1 }
            enterList(node, name: name)
            visitChildren(of: node, depth: depth)
            exitList(name: name)
            if name == "nav" { navigationDepth -= 1 }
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
            // Only the bitmap images inside an SVG wrapper are kept (the usual cover page markup),
            // each a block of its own; an SVG with none leaves the text around it as it was.
            let hrefs = node.descendants(named: "image")
                .compactMap { $0.attribute("href", prefix: "xlink") ?? $0.attribute("href") }
                .filter { resolveResource($0) != nil }
            if !hrefs.isEmpty { breakBlock() }
            recordAnchor(node)
            for href in hrefs {
                appendImage(href: href, alt: nil)
                breakBlock()
            }

        // Links, footnote markers among them, and other inline elements keep their text;
        // the built-in TTS rules (`BuiltInTTSRules`) leave the markers out of the audio.
        case .inline:
            recordAnchor(node)
            visitChildren(of: node, depth: depth)
        }
    }

    // MARK: Lists and thematic breaks

    // Kept out of `visitElement`, whose frame is on the stack once per level of nesting.
    @inline(never)
    private mutating func enterList(_ node: LXNode, name: String) {
        switch name {
        case "ol":
            let isReversed = node.attribute("reversed") != nil
            let start = node.attribute("start").flatMap(Self.integer)
                ?? (isReversed ? node.children(named: "li").count : 1)
            lists.append((start, isReversed ? -1 : 1, node.attribute("type") ?? "1"))
        case "ul", "menu", "dir":
            lists.append(nil)
        case "li":
            // An enclosing item whose number is still pending starts with this nested list.
            let outer = pendingMarker
            guard let list = lists.last, var counter = list else { return }
            if let value = node.attribute("value").flatMap(Self.integer) { counter.next = value }
            if navigationDepth == 0 {
                let label = Self.label(of: counter.next, type: counter.type)
                pendingMarker = ((outer?.text ?? "") + label + ". ", label)
            }
            counter.next += counter.step
            lists[lists.count - 1] = counter
        case "hr":
            let start = rawLength
            append("\u{2E3B}")
            thematicBreaks.append(start..<rawLength)
        default:
            break
        }
    }

    @inline(never)
    private mutating func exitList(name: String) {
        switch name {
        case "ol", "ul", "menu", "dir": if !lists.isEmpty { lists.removeLast() }
        case "li": pendingMarker = nil
        default: break
        }
    }

    /// An item's number as its list's `type` writes it: "1", "a"/"A" (z, aa, ab, ...),
    /// "i"/"I" (to 3,999); decimal for any other type and for a number those cannot write.
    static func label(of number: Int, type: String) -> String {
        switch type {
        case "a" where number > 0, "A" where number > 0:
            var letters = ""
            var rest = number
            while rest > 0 {
                rest -= 1
                letters = String(UnicodeScalar(UInt8(97 + rest % 26))) + letters
                rest /= 26
            }
            return type == "A" ? letters.uppercased() : letters
        case "i" where (1...3_999).contains(number), "I" where (1...3_999).contains(number):
            let numerals = [
                (1_000, "m"), (900, "cm"), (500, "d"), (400, "cd"), (100, "c"), (90, "xc"),
                (50, "l"), (40, "xl"), (10, "x"), (9, "ix"), (5, "v"), (4, "iv"), (1, "i"),
            ]
            var roman = ""
            var rest = number
            for (value, numeral) in numerals {
                while rest >= value {
                    roman += numeral
                    rest -= value
                }
            }
            return type == "I" ? roman.uppercased() : roman
        default:
            return String(number)
        }
    }

    /// Whether an item's text starts with its own number ("3." or "3、" for "3"): a list
    /// that hides its markers and writes them in the text.
    static func startsWithNumber(_ text: Substring.UnicodeScalarView, label: String) -> Bool {
        guard !label.isEmpty else { return false }
        let rest = text.drop { $0.properties.isWhitespace }
        let labelScalars = label.unicodeScalars
        guard rest.starts(with: labelScalars) else { return false }
        let after = rest.dropFirst(labelScalars.count)
        guard let mark = after.first, mark == "." || mark == "\u{FF0E}" || mark == "\u{3001}" else { return false }
        // "1.5 liters" is not a number "1".
        guard let next = after.dropFirst().first else { return true }
        return next.properties.numericType == nil
    }

    /// An attribute's integer (`start="3"`, `value="-1"`); nil for anything else.
    private static func integer(_ value: String) -> Int? {
        Int(value.trimmingCharacters(in: .whitespaces)).flatMap { abs($0) < 1_000_000_000 ? $0 : nil }
    }

    /// Writes the pending list item's number, before its first text or image.
    private mutating func writePendingMarker() {
        guard let marker = pendingMarker else { return }
        pendingMarker = nil
        let start = rawLength
        for scalar in marker.text.unicodeScalars { append(scalar) }
        markers[start] = rawLength
    }

    /// `range` without the list item number it starts with, if it does.
    private func withoutMarker(_ range: Range<Int>) -> Range<Int> {
        guard let end = markers[range.lowerBound], end <= range.upperBound else { return range }
        return end..<range.upperBound
    }

    // MARK: Raw text

    private mutating func append(_ scalar: Unicode.Scalar) {
        raw.append(scalar)
        rawLength += scalar.value > 0xFFFF ? 2 : 1
        endsWithBreak = scalar == "\n"
        if !scalar.properties.isWhitespace {
            hasContent = true
            if navigationDepth == 0, scalar != "\u{FFFC}" { lengthOutsideNavigation += scalar.value > 0xFFFF ? 2 : 1 }
        }
    }

    private mutating func breakBlock() {
        if !endsWithBreak { append("\n") }
    }

    private mutating func appendText(_ text: String) {
        if let marker = pendingMarker, text.unicodeScalars.contains(where: { !$0.properties.isWhitespace }),
           Self.startsWithNumber(Substring(text).unicodeScalars, label: marker.label) {
            // The item writes its number itself; an enclosing item's still goes first.
            let outer = marker.text.dropLast(marker.label.count + 2)
            pendingMarker = outer.isEmpty ? nil : (String(outer), "")
        }
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0A, 0x0B, 0x0C, 0x0D, 0x85:
                // Source line breaks are plain whitespace, except in <pre>.
                append(preformattedDepth > 0 ? "\n" : " ")
            case 0xFFFC:
                // Reserved for attachments.
                continue
            default:
                if pendingMarker != nil, !scalar.properties.isWhitespace { writePendingMarker() }
                append(scalar)
            }
        }
    }

    private mutating func appendImage(href: String?, alt: String?) {
        guard let href, let resource = resolveResource(href) else { return }
        let altText = alt.map(TextNormalizer.normalizeLine).flatMap { $0.isEmpty ? nil : $0 }
        writePendingMarker()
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
        document.lengthOutsideNavigation = lengthOutsideNavigation

        var structureRuns = runs.map {
            ChapterContent.StyleRun(range: normalized.range(forSourceRange: withoutMarker($0.range)), kind: $0.kind)
        }
        for thematicBreak in thematicBreaks {
            let range = normalized.range(forSourceRange: thematicBreak)
            structureRuns.append(ChapterContent.StyleRun(range: range, kind: .alignment(.center)))
            structureRuns.append(ChapterContent.StyleRun(range: range, kind: .noIndent))
        }
        document.styleRuns = styles.runs(in: normalized, rawLength: rawLength, structure: structureRuns)
        if !thematicBreaks.isEmpty {
            // The book's styles may center a break's paragraph too: one run of each.
            var seen = Set<ChapterContent.StyleRun>()
            document.styleRuns.removeAll { !seen.insert($0).inserted }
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

        for heading in headings {
            let range = normalized.range(forSourceRange: withoutMarker(heading.range))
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
