import Foundation

/// GitHub-style footnotes in Markdown, which Foundation's parser leaves as text ("[^1]", and
/// "[^1]: …" as a paragraph): taken out of the text before it is parsed.
///
/// - A definition is a line that starts, indented at most three spaces, with `[^label]:`; its
///   text is the rest of that line, the lines after it that continue its paragraph (lazy
///   continuation), and the lines after it indented four columns or more, blank lines among
///   them, with four columns taken off: further paragraphs, lists, code. Labels have no
///   white space and match without regard to case; the first definition of a label counts.
///   Every definition is taken out of the text (a blank line stays in its place), and a
///   definition no reference names is dropped.
/// - A reference is `[^label]` outside code (fenced and indented code blocks, code spans),
///   literal HTML blocks and the definitions, not escaped (`\[^1]`), naming a definition: it
///   becomes a `NoteMarker` with the note's key, the notes keyed 1, 2, ... in the order of
///   their first references here. A reference naming no definition is left as written.
/// - Numbers: the converter numbers the notes in the order of the references it writes
///   (`MarkdownConverter`), as GitHub numbers them, so a reference in text the parser drops
///   (an image's alt text, an inline tag) takes no number, and a note referred to only there
///   is left out. In a note's own text (`notesMarkdown(numbers:)`), a reference to a note
///   that has a number becomes its marker too; others are left as written.
/// - Bounds: at most `RichDocument.maxNotes` definitions, each at most `maxDefinitionLength`
///   bytes; what lies beyond is not taken for a definition and is left to the parser as it
///   was before notes were read (which takes a one-line "[^x]: y" for a link definition). At
///   most `RichDocument.maxReferences` references, the text's first, then the notes'; the
///   rest stay as written. The work is linear in the text.
///
/// Containers are followed only as far as the line kinds above need: a definition inside a
/// block quote or a list item is not taken, and its references stay as written.
struct MarkdownFootnotes: Sendable {
    struct Note: Sendable, Equatable {
        /// What the text's markers for it carry.
        var key: Int
        /// The definition's Markdown, its references as written.
        var markdown: String
    }

    /// The notes the text refers to, by key: the note of key k is `notes[k - 1]`.
    private(set) var notes: [Note] = []
    /// Normalized label -> key.
    private var keys: [String: Int] = [:]
    /// References the notes' own text may still have (`RichDocument.maxReferences`).
    private var referencesLeft = 0

    /// Longest definition taken, in UTF-8 bytes of the source (its lines together).
    static let maxDefinitionLength = 64 << 10
    /// Longest label, in UTF-8 bytes (CommonMark's for link labels).
    static let maxLabelLength = 999

    /// No notes.
    init() {}

    /// Takes the footnotes out of `text`: its definitions, and its references as markers.
    /// - Parameter maxReferences: `RichDocument.maxReferences`, or another for a test.
    init(taking text: inout String, maxReferences: Int = RichDocument.maxReferences) {
        guard NoteMarker.contains("[^", in: text) else { return }
        let lines = Self.lines(of: text)
        let blocks = Self.blocks(of: lines, takesDefinitions: true)

        var definitions: [String: String] = [:]
        for case .definition(_, let label, let markdown) in blocks where definitions[label] == nil {
            definitions[label] = markdown
        }
        guard !definitions.isEmpty else { return }

        var keys: [String: Int] = [:]
        var referencesLeft = maxReferences
        var output: [UInt8] = []
        output.reserveCapacity(text.utf8.count)
        for (position, block) in blocks.enumerated() {
            if position > 0 { output.append(0x0A) }
            switch block {
            case .literal(let range):
                Self.append(lines[range], to: &output)
            case .definition:
                break
            case .text(let range):
                Self.appendReplacingReferences(in: lines[range], to: &output, referencesLeft: &referencesLeft) { label in
                    guard definitions[label] != nil else { return nil }
                    if let key = keys[label] { return key }
                    let key = keys.count + 1
                    keys[label] = key
                    return key
                }
            }
        }
        text = String(decoding: output, as: UTF8.self)
        self.keys = keys
        self.referencesLeft = referencesLeft
        notes = keys.sorted { $0.value < $1.value }.compactMap { label, key in
            definitions[label].map { Note(key: key, markdown: $0) }
        }
    }

    /// The Markdown of every note `numbers` (key -> number: those the converted text refers
    /// to) numbers, in the order of the numbers: its references to such notes as their
    /// markers, the others as written.
    func notesMarkdown(numbers: [Int: Int]) -> [(number: Int, markdown: String)] {
        var referencesLeft = referencesLeft
        var result: [(number: Int, markdown: String)] = []
        for (number, note) in notes.compactMap({ note in numbers[note.key].map { ($0, note) } }).sorted(by: { $0.0 < $1.0 }) {
            let lines = Self.lines(of: note.markdown)
            var output: [UInt8] = []
            for (position, block) in Self.blocks(of: lines, takesDefinitions: false).enumerated() {
                if position > 0 { output.append(0x0A) }
                switch block {
                case .literal(let range):
                    Self.append(lines[range], to: &output)
                case .definition:
                    break
                case .text(let range):
                    Self.appendReplacingReferences(in: lines[range], to: &output, referencesLeft: &referencesLeft) { label in
                        keys[label].flatMap { numbers[$0] != nil ? $0 : nil }
                    }
                }
            }
            result.append((number, String(decoding: output, as: UTF8.self)))
        }
        return result
    }

    // MARK: Lines

    /// Stretches of lines: text where references are looked for (one paragraph's lines, or
    /// one heading, so code spans are matched within it), lines left as they are, and
    /// definitions, each standing for its lines (which leave a blank line).
    private enum Block {
        case text(Range<Int>)
        case literal(Range<Int>)
        case definition(lines: Range<Int>, label: String, markdown: String)
    }

    /// The text's lines, without their line breaks.
    private static func lines(of text: String) -> [Substring] {
        text.utf8.split(separator: 0x0A, omittingEmptySubsequences: false).map { Substring($0) }
    }

    private static func blocks(of lines: [Substring], takesDefinitions: Bool) -> [Block] {
        var blocks: [Block] = []
        var literal = LiteralBlocks()
        var definitionCount = 0
        var paragraphStart: Int?
        var inHTMLBlock = false
        var inIndentedCode = false
        var inList = false
        var previousBlank = true
        /// The line before was paragraph text, which a line can continue lazily.
        var previousText = false

        func endParagraph(at index: Int) {
            if let start = paragraphStart { blocks.append(.text(start..<index)) }
            paragraphStart = nil
        }
        func addLiteral(_ index: Int) {
            if case .literal(let range) = blocks.last, range.upperBound == index {
                blocks[blocks.count - 1] = .literal(range.lowerBound..<(index + 1))
            } else {
                blocks.append(.literal(index..<(index + 1)))
            }
        }

        var index = 0
        while index < lines.count {
            let line = lines[index]
            if literal.isOpen {
                literal.take(line)
                addLiteral(index)
                index += 1
                continue
            }
            let blank = isBlank(line)
            if inHTMLBlock {
                inHTMLBlock = !blank
                addLiteral(index)
                previousBlank = blank
                index += 1
                continue
            }
            if blank {
                endParagraph(at: index)
                addLiteral(index)
                previousBlank = true
                previousText = false
                index += 1
                continue
            }
            let indent = columns(of: line)
            if indent >= 4, inIndentedCode || (!previousText && !inList) {
                endParagraph(at: index)
                inIndentedCode = true
                addLiteral(index)
                previousBlank = false
                index += 1
                continue
            }
            inIndentedCode = false
            if indent <= 3, takesDefinitions, definitionCount < RichDocument.maxNotes,
               let definition = definition(at: index, in: lines) {
                endParagraph(at: index)
                definitionCount += 1
                blocks.append(.definition(lines: index..<definition.end, label: definition.label, markdown: definition.markdown))
                index = definition.end
                previousBlank = false
                previousText = false
                inList = false
                continue
            }
            if indent <= 3, LiteralBlocks.opensBlock(line) {
                endParagraph(at: index)
                literal.take(line)
                addLiteral(index)
                previousBlank = false
                previousText = false
                index += 1
                continue
            }
            if indent <= 3, opensHTMLBlock(line, canInterruptParagraph: !previousText) {
                endParagraph(at: index)
                inHTMLBlock = true
                addLiteral(index)
                previousBlank = false
                previousText = false
                index += 1
                continue
            }
            if indent <= 3, isHeading(line) || isThematicBreak(line) {
                endParagraph(at: index)
                blocks.append(.text(index..<(index + 1)))
                previousBlank = false
                previousText = false
                index += 1
                continue
            }
            if indent <= 3, startsListItem(line) {
                inList = true
            } else if indent == 0, previousBlank {
                inList = false
            }
            if paragraphStart == nil || previousBlank { endParagraph(at: index); paragraphStart = index }
            previousBlank = false
            previousText = true
            index += 1
        }
        endParagraph(at: lines.count)
        return blocks
    }

    /// The definition that starts at line `start`: its label (normalized), its Markdown,
    /// and the line after its last; nil when the line starts none, or the definition is
    /// longer than `maxDefinitionLength`.
    private static func definition(
        at start: Int, in lines: [Substring]
    ) -> (label: String, markdown: String, end: Int)? {
        let line = lines[start]
        let utf8 = line.utf8
        var index = utf8.startIndex
        var spaces = 0
        while index < utf8.endIndex, utf8[index] == 0x20, spaces < 3 {
            index = utf8.index(after: index)
            spaces += 1
        }
        guard index < utf8.endIndex, utf8[index] == UInt8(ascii: "[") else { return nil }
        index = utf8.index(after: index)
        guard let (label, afterLabel) = label(in: utf8, from: index),
              afterLabel < utf8.endIndex, utf8[afterLabel] == UInt8(ascii: ":")
        else { return nil }
        var contentStart = utf8.index(after: afterLabel)
        while contentStart < utf8.endIndex, utf8[contentStart] == 0x20 || utf8[contentStart] == 0x09 {
            contentStart = utf8.index(after: contentStart)
        }

        var length = utf8.count
        guard length <= maxDefinitionLength else { return nil }
        var markdown: [UInt8] = Array(utf8[contentStart...])
        var end = start + 1
        var next = start + 1
        var blanks = 0
        var continuesParagraph = !markdown.isEmpty
        while next < lines.count {
            let candidate = lines[next]
            if isBlank(candidate) {
                blanks += 1
                next += 1
                continue
            }
            if columns(of: candidate) >= 4 {
                for _ in 0..<blanks { markdown.append(0x0A) }
                markdown.append(0x0A)
                markdown += unindented(candidate).utf8
                continuesParagraph = true
            } else if blanks == 0, continuesParagraph, continuesLazily(candidate) {
                markdown.append(0x0A)
                markdown += candidate.utf8
            } else {
                break
            }
            length += blanks + 1 + candidate.utf8.count
            guard length <= maxDefinitionLength else { return nil }
            blanks = 0
            next += 1
            end = next
        }
        return (label, String(decoding: markdown, as: UTF8.self), end)
    }

    /// The label of `[^label]` whose "^" is at `start`, normalized, and the index after its
    /// "]"; nil when there is none there.
    private static func label<C: BidirectionalCollection>(in bytes: C, from start: C.Index) -> (String, C.Index)?
    where C.Element == UInt8 {
        guard start < bytes.endIndex, bytes[start] == UInt8(ascii: "^") else { return nil }
        var index = bytes.index(after: start)
        let labelStart = index
        var count = 0
        while index < bytes.endIndex {
            let byte = bytes[index]
            if byte == UInt8(ascii: "]") { break }
            if byte == UInt8(ascii: "[") || byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0 {
                return nil
            }
            count += 1
            guard count <= maxLabelLength else { return nil }
            index = bytes.index(after: index)
        }
        guard count > 0, index < bytes.endIndex else { return nil }
        let label = String(decoding: bytes[labelStart..<index], as: UTF8.self).lowercased()
        return (label, bytes.index(after: index))
    }

    private static func isBlank(_ line: Substring) -> Bool {
        line.utf8.allSatisfy { $0 == 0x20 || $0 == 0x09 }
    }

    /// How far the line is indented, a tab reaching the next multiple of four.
    private static func columns(of line: Substring) -> Int {
        var columns = 0
        for byte in line.utf8 {
            if byte == 0x20 { columns += 1 } else if byte == 0x09 { columns += 4 - columns % 4 } else { break }
        }
        return columns
    }

    /// The line with four columns of its indent taken off.
    private static func unindented(_ line: Substring) -> Substring {
        var columns = 0
        var index = line.startIndex
        while index < line.endIndex, columns < 4 {
            if line[index] == " " { columns += 1 } else if line[index] == "\t" { columns += 4 - columns % 4 } else { break }
            index = line.index(after: index)
        }
        return line[index...]
    }

    /// A line that continues a paragraph rather than starting a block of its own (or
    /// another definition).
    private static func continuesLazily(_ line: Substring) -> Bool {
        let trimmed = line.drop { $0 == " " }
        guard let first = trimmed.first else { return false }
        if first == "#" || first == ">" || first == "<" || LiteralBlocks.opensBlock(line) || isThematicBreak(line)
            || startsListItem(line) {
            return false
        }
        if first == "[", trimmed.dropFirst().first == "^", let (_, end) = label(in: trimmed.utf8, from: trimmed.utf8.index(after: trimmed.utf8.startIndex)),
           end < trimmed.utf8.endIndex, trimmed.utf8[end] == UInt8(ascii: ":") {
            return false
        }
        return true
    }

    private static func isHeading(_ line: Substring) -> Bool {
        let trimmed = line.drop { $0 == " " }
        let hashes = trimmed.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return false }
        let rest = trimmed.dropFirst(hashes)
        return rest.isEmpty || rest.first == " " || rest.first == "\t"
    }

    /// Three or more "*", "-" or "_" alone on the line, spaces between allowed.
    private static func isThematicBreak(_ line: Substring) -> Bool {
        guard let first = line.first(where: { $0 != " " && $0 != "\t" }), "*-_".contains(first) else { return false }
        let marks = line.filter { $0 != " " && $0 != "\t" }
        return marks.count >= 3 && marks.allSatisfy { $0 == first }
    }

    /// A bullet ("-", "+", "*") or an ordered marker (up to nine digits, "." or ")"), then
    /// white space or the line's end.
    private static func startsListItem(_ line: Substring) -> Bool {
        let trimmed = line.drop { $0 == " " }
        guard let first = trimmed.first else { return false }
        var rest: Substring
        if "-+*".contains(first) {
            rest = trimmed.dropFirst()
        } else {
            let digits = trimmed.prefix { $0.isASCII && $0.isNumber }
            guard (1...9).contains(digits.count) else { return false }
            rest = trimmed.dropFirst(digits.count)
            guard let delimiter = rest.first, delimiter == "." || delimiter == ")" else { return false }
            rest = rest.dropFirst()
        }
        return rest.isEmpty || rest.first == " " || rest.first == "\t"
    }

    /// The tags that open an HTML block a blank line ends (CommonMark's kind 6).
    private static let blockTags: Set<String> = [
        "address", "article", "aside", "base", "basefont", "blockquote", "body", "caption", "center", "col", "colgroup",
        "dd", "details", "dialog", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form", "frame",
        "frameset", "h1", "h2", "h3", "h4", "h5", "h6", "head", "header", "hr", "html", "iframe", "legend", "li", "link",
        "main", "menu", "menuitem", "nav", "noframes", "ol", "optgroup", "option", "p", "param", "search", "section",
        "summary", "table", "tbody", "td", "tfoot", "th", "thead", "title", "tr", "track", "ul",
    ]

    /// The line opens an HTML block that a blank line ends: one of `blockTags`, or (where it
    /// does not interrupt a paragraph) any tag alone on the line.
    private static func opensHTMLBlock(_ line: Substring, canInterruptParagraph: Bool) -> Bool {
        let trimmed = line.drop { $0 == " " }
        guard trimmed.first == "<" else { return false }
        var name = trimmed.dropFirst()
        if name.first == "/" { name = name.dropFirst() }
        let tag = name.prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        guard let first = tag.first, first.isLetter else { return false }
        let after = name.dropFirst(tag.count).first
        if blockTags.contains(tag.lowercased()), after == nil || after == " " || after == "\t" || after == ">" || after == "/" {
            return true
        }
        let end = trimmed.trimmingCharacters(in: .whitespaces)
        return canInterruptParagraph && end.hasSuffix(">") && end.dropFirst().firstIndex(of: "<") == nil
    }

    // MARK: References

    private static func append(_ lines: ArraySlice<Substring>, to output: inout [UInt8]) {
        for (position, line) in lines.enumerated() {
            if position > 0 { output.append(0x0A) }
            output += line.utf8
        }
    }

    /// The lines (one paragraph, or one heading) with every reference outside code spans
    /// that `key` gives a key for as that note's marker, as long as `referencesLeft` lasts.
    private static func appendReplacingReferences(
        in lines: ArraySlice<Substring>, to output: inout [UInt8], referencesLeft: inout Int, key: (String) -> Int?
    ) {
        var bytes: [UInt8] = []
        append(lines, to: &bytes)
        guard referencesLeft > 0, bytes.count >= 4, bytes.contains(UInt8(ascii: "^")) else {
            output += bytes
            return
        }
        let spans = codeSpans(in: bytes)
        var span = 0
        var copied = 0
        var index = 0
        while index + 1 < bytes.count, referencesLeft > 0 {
            while span < spans.count, spans[span].upperBound <= index { span += 1 }
            if span < spans.count, spans[span].contains(index) {
                index = spans[span].upperBound
                continue
            }
            guard bytes[index] == UInt8(ascii: "["), bytes[index + 1] == UInt8(ascii: "^"), !isEscaped(index, in: bytes),
                  let (label, end) = label(in: bytes, from: index + 1),
                  span >= spans.count || spans[span].lowerBound >= end,
                  let found = key(label)
            else {
                index += 1
                continue
            }
            output += bytes[copied..<index]
            output += NoteMarker.reference(found).utf8
            referencesLeft -= 1
            copied = end
            index = end
        }
        output += bytes[copied...]
    }

    /// An odd number of backslashes comes just before `index`.
    private static func isEscaped(_ index: Int, in bytes: [UInt8]) -> Bool {
        var count = 0
        var before = index - 1
        while before >= 0, bytes[before] == UInt8(ascii: "\\") {
            count += 1
            before -= 1
        }
        return count % 2 == 1
    }

    /// The code spans of a paragraph: from a run of backticks to the next run of the same
    /// length (a run without one is text). Found in linear time: each length's runs are
    /// listed once, and each list is walked forward only.
    private static func codeSpans(in bytes: [UInt8]) -> [Range<Int>] {
        var runs: [(start: Int, length: Int)] = []
        var index = 0
        while index < bytes.count {
            guard bytes[index] == UInt8(ascii: "`") else {
                index += 1
                continue
            }
            let start = index
            while index < bytes.count, bytes[index] == UInt8(ascii: "`") { index += 1 }
            runs.append((start, index - start))
        }
        guard runs.count > 1 else { return [] }
        var byLength: [Int: [Int]] = [:]
        for (position, run) in runs.enumerated() { byLength[run.length, default: []].append(position) }
        var cursors: [Int: Int] = [:]
        var spans: [Range<Int>] = []
        var position = 0
        while position < runs.count {
            let run = runs[position]
            let candidates = byLength[run.length] ?? []
            var cursor = cursors[run.length] ?? 0
            while cursor < candidates.count, candidates[cursor] <= position { cursor += 1 }
            cursors[run.length] = cursor
            if cursor < candidates.count {
                let closing = runs[candidates[cursor]]
                spans.append(run.start..<(closing.start + closing.length))
                position = candidates[cursor] + 1
            } else {
                position += 1
            }
        }
        return spans
    }
}
