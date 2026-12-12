import CoreModel
import Foundation
import TXTImport

/// A Markdown file's text before it is parsed: decoded, with "\n" line ends, its YAML front
/// matter taken off, its footnotes taken out (`MarkdownFootnotes`), its block quotes nested
/// at most `maxQuoteDepth` deep, and cut into pieces the parser takes one at a time.
struct MarkdownSource {
    /// The text, without front matter and footnote definitions, its footnote references as
    /// `NoteMarker`s carrying their notes' keys.
    var text: String
    /// `title:` and `author:` from the front matter.
    var title: String?
    var author: String?
    /// The footnotes the text refers to, each parsed on its own (`noteInputs(numbers:)`).
    private var footnotes = MarkdownFootnotes()

    /// - Parameters:
    ///   - encoding: the encoding the user picked, instead of detecting one (as TXT's
    ///     `TXTBook.Options.encoding`); honored even when the text looks wrong, so the user
    ///     can pick again.
    ///   - maxReferences: `RichDocument.maxReferences`, or another for a test.
    /// - Throws: `BookImportError.encodingUndetermined` when the bytes do not decode to text.
    init(_ data: Data, encoding: String.Encoding? = nil, maxReferences: Int = RichDocument.maxReferences) throws {
        let decoded: String
        if let encoding {
            guard let text = TXTEncoding.decode(data, as: encoding)?.text else { throw BookImportError.encodingUndetermined }
            decoded = text
        } else {
            guard let text = Self.decode(data), Self.looksLikeText(text) else { throw BookImportError.encodingUndetermined }
            decoded = text
        }
        text = Self.withNewlineLineEnds(decoded)
        takeFrontMatter()
        footnotes = MarkdownFootnotes(taking: &text, maxReferences: maxReferences)
        text = Self.limitingQuoteDepth(text)
    }

    /// How many notes the text's markers may name: their keys are 1 through this.
    var noteCount: Int { footnotes.notes.count }

    /// What the parser is given for each note `numbers` numbers (key -> number: the notes
    /// the converted text refers to, `MarkdownConverter.noteNumbers`), in the order of the
    /// numbers: the note's Markdown (`MarkdownFootnotes.notesMarkdown(numbers:)`), its block
    /// quotes nested at most `maxQuoteDepth` deep, and after it the file's link reference
    /// definitions its links name, as `parserInputs(length:)` gives each piece of the text.
    func noteInputs(numbers: [Int: Int]) -> [(number: Int, markdown: String)] {
        let notes = footnotes.notesMarkdown(numbers: numbers)
        guard !notes.isEmpty else { return [] }
        let definitions = linkDefinitions()
        return notes.map { note in
            let markdown = Self.limitingQuoteDepth(note.markdown)
            var blocks = LiteralBlocks()
            Self.forEachLine(in: markdown) { line, _ in blocks.take(line) }
            return (note.number, Self.withDefinitions(Substring(markdown), endsInsideLiteral: blocks.isOpen, from: definitions))
        }
    }

    // MARK: Encoding

    /// UTF-8, UTF-32 or UTF-16 by byte order mark (UTF-32's before UTF-16's, whose little-
    /// endian mark begins it), valid UTF-8, else the encoding TXTImport detects (GB18030 or
    /// Big5 for Chinese), damaged bytes replaced.
    static func decode(_ data: Data) -> String? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: data.dropFirst(3), as: UTF8.self) }
        if data.starts(with: [0xFF, 0xFE, 0x00, 0x00]) || data.starts(with: [0x00, 0x00, 0xFE, 0xFF]) {
            let littleEndian = data.first == 0xFF
            let body = data.dropFirst(4)
            var scalars = String.UnicodeScalarView()
            for index in 0..<(body.count / 4) {
                let bytes = (0..<4).map { UInt32(body[body.startIndex + 4 * index + $0]) }
                let value = littleEndian
                    ? bytes[0] | bytes[1] << 8 | bytes[2] << 16 | bytes[3] << 24
                    : bytes[0] << 24 | bytes[1] << 16 | bytes[2] << 8 | bytes[3]
                scalars.append(Unicode.Scalar(value) ?? "\u{FFFD}")
            }
            return String(scalars)
        }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            let littleEndian = data.first == 0xFF
            let body = data.dropFirst(2)
            var units = [UInt16](repeating: 0, count: body.count / 2)
            for index in units.indices {
                let first = UInt16(body[body.startIndex + 2 * index]), second = UInt16(body[body.startIndex + 2 * index + 1])
                units[index] = littleEndian ? first | second << 8 : first << 8 | second
            }
            return String(decoding: units, as: UTF16.self)
        }
        if let text = String(data: data, encoding: .utf8) { return text }
        let encoding = TXTEncoding.detect(data).encoding
        if encoding == .utf8 { return String(decoding: data, as: UTF8.self) }
        if let text = String(data: data, encoding: encoding) { return text }
        var converted: NSString?
        let found = NSString.stringEncoding(
            for: data,
            encodingOptions: [.suggestedEncodingsKey: [encoding.rawValue], .useOnlySuggestedEncodingsKey: true, .allowLossyKey: true],
            convertedString: &converted, usedLossyConversion: nil)
        return found != 0 ? converted as String? : nil
    }

    /// False for decoded binary data: too many control or replacement characters (TXT's test).
    static func looksLikeText(_ text: String) -> Bool {
        var total = 0, bad = 0
        for scalar in text.unicodeScalars.prefix(200_000) {
            total += 1
            switch scalar.value {
            case 0x09...0x0D: break
            case 0x00...0x1F, 0x7F...0x9F, 0xFFFD, 0xFFFE, 0xFFFF: bad += 1
            default: break
            }
        }
        return bad * 50 <= total
    }

    /// Windows ("\r\n") and old Mac ("\r") line ends as "\n". Swift takes "\r\n" for one
    /// character, which no search for "\n" finds: unchanged, a file saved on Windows would
    /// be one long line to the front matter and the piece cutter.
    static func withNewlineLineEnds(_ text: String) -> String {
        guard text.utf8.contains(0x0D) else { return text }
        return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    // MARK: Lines

    /// Calls `body` with every line of `text` (without its "\n") and where the next one starts.
    private static func forEachLine(in text: String, _ body: (_ line: Substring, _ next: String.Index) -> Void) {
        let utf8 = text.utf8
        var lineStart = text.startIndex
        while lineStart < text.endIndex {
            // "\n" is always a character of its own once "\r\n" is gone.
            let newline = utf8[lineStart...].firstIndex(of: 0x0A)
            body(text[lineStart..<(newline ?? text.endIndex)], newline.map { utf8.index(after: $0) } ?? text.endIndex)
            lineStart = newline.map { utf8.index(after: $0) } ?? text.endIndex
        }
    }

    // MARK: Front matter

    /// Longest front matter looked for, in UTF-16 units.
    static let maxFrontMatterLength = 16 << 10

    /// A YAML block between `---` lines at the very start is metadata, not text (the parser
    /// would show it as a rule and a heading): its `title` and `author` are kept, the rest
    /// dropped. Every line of the block must read as YAML (`key: value`, an indented or
    /// `- ` continuation, a comment), so a story that opens with a rule keeps its text.
    private mutating func takeFrontMatter() {
        var lineStart = text.startIndex
        var length = 0
        /// The line at `lineStart` without its line break, and where the next one starts.
        func line() -> (text: Substring, end: String.Index)? {
            guard lineStart < text.endIndex else { return nil }
            let newline = text.utf8[lineStart...].firstIndex(of: 0x0A)
            let end = newline.map { text.utf8.index(after: $0) } ?? text.endIndex
            return (text[lineStart..<(newline ?? text.endIndex)], end)
        }
        guard let opening = line(), opening.text.trimmingCharacters(in: .whitespaces) == "---" else { return }
        lineStart = opening.end
        var fields: [(key: String, value: String)] = []
        while let next = line() {
            length += next.text.utf16.count + 1
            guard length <= Self.maxFrontMatterLength else { return }
            let trimmed = next.text.trimmingCharacters(in: .whitespaces)
            if trimmed == "---" || trimmed == "..." {
                guard !fields.isEmpty else { return }
                for field in fields { take(field.key, field.value) }
                text = String(text[next.end...])
                return
            }
            if let colon = next.text.firstIndex(of: ":"),
               next.text[..<colon].range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil {
                fields.append((String(next.text[..<colon]).lowercased(), String(next.text[next.text.index(after: colon)...])))
            } else if !(trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.hasPrefix("- ")
                        || next.text.first == " " || next.text.first == "\t") {
                return
            }
            lineStart = next.end
        }
    }

    private mutating func take(_ key: String, _ raw: String) {
        var value = raw.trimmingCharacters(in: .whitespaces)
        if value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" {
            value = String(value.dropFirst().dropLast())
        }
        let line = TextNormalizer.normalizeLine(value)
        guard !line.isEmpty else { return }
        if key == "title", title == nil { title = line }
        if key == "author" || key == "authors", author == nil { author = line }
    }

    // MARK: Quote depth

    /// Deepest block quote nesting kept. The parser gives every run of text one presentation
    /// intent per level it is nested in, and each line of lazy continuation text after a
    /// deep quote is such a run: 10,000 levels followed by 2,000 lines (150 KB) took it 5 s
    /// and 1.3 GB (measured on a Mac). No book nests quotes anywhere near this deep.
    static let maxQuoteDepth = 16

    /// The text with the quote markers (`>`) a line opens beyond `maxQuoteDepth` taken out,
    /// outside fenced code and literal HTML blocks (`LiteralBlocks`).
    static func limitingQuoteDepth(_ text: String) -> String {
        var quoteMarkers = 0
        for byte in text.utf8 where byte == UInt8(ascii: ">") {
            quoteMarkers += 1
            if quoteMarkers > maxQuoteDepth { break }
        }
        guard quoteMarkers > maxQuoteDepth else { return text }
        var result = ""
        var copied = text.startIndex
        var blocks = LiteralBlocks()
        forEachLine(in: text) { line, _ in
            if !blocks.isOpen, let limited = limitedQuotes(line) {
                result += text[copied..<line.startIndex]
                result += limited
                copied = line.endIndex
            }
            blocks.take(line)
        }
        guard copied > text.startIndex else { return text }
        result += text[copied...]
        return result
    }

    /// The line with its quote markers beyond `maxQuoteDepth` (and the spaces after them)
    /// taken out; nil when it opens no more quotes than that. The markers are those of the
    /// line's container prefix: `>`, white space and list markers, up to its text.
    private static func limitedQuotes(_ line: Substring) -> String? {
        var markers = 0
        var index = line.startIndex
        scan: while index < line.endIndex {
            switch line[index] {
            case ">":
                markers += 1
            case " ", "\t":
                break
            case "-", "+", "*":
                // A bullet when a space or a tab follows.
                let next = line.index(after: index)
                guard next < line.endIndex, line[next] == " " || line[next] == "\t" else { break scan }
            case "0"..."9":
                // An ordered list marker: up to nine digits, "." or ")", then a space or a tab.
                var end = index
                var digits = 0
                while end < line.endIndex, digits < 9, ("0"..."9").contains(line[end]) {
                    end = line.index(after: end)
                    digits += 1
                }
                guard end < line.endIndex, line[end] == "." || line[end] == ")" else { break scan }
                let next = line.index(after: end)
                guard next < line.endIndex, line[next] == " " || line[next] == "\t" else { break scan }
                index = end
            default:
                break scan
            }
            index = line.index(after: index)
        }
        guard markers > maxQuoteDepth else { return nil }
        var kept = 0
        var dropping = false
        var limited = ""
        for character in line[..<index] {
            if character == ">" {
                kept += 1
                dropping = kept > maxQuoteDepth
                if dropping { continue }
            } else if dropping, character == " " || character == "\t" {
                continue
            } else {
                dropping = false
            }
            limited.append(character)
        }
        limited += line[index...]
        return limited
    }

    // MARK: Pieces

    /// The parser is given pieces of about this many UTF-8 bytes. Measured on a Mac, 5 MB of
    /// Markdown at once took 5.3 s and 250 MB; in pieces, 6 MB takes about 1.5 s, the memory
    /// of one piece at a time.
    static let pieceLength = 256 << 10
    /// A piece is cut anyway once it is this many times `pieceLength` with no place where a new
    /// block starts (one long list or table, a file without blank lines, one long line): the
    /// parser spends about 900 bytes on every run of text, and a piece of 4 MB with a run every
    /// two characters took it 1.9 GB (measured). Fenced code and literal HTML blocks are one
    /// run each, never cut.
    static let forcedCutFactor = 4

    /// One piece of the text, and whether fenced code or a literal HTML block is still open at
    /// its end (only the last piece's can be).
    private struct Piece {
        var text: Substring
        var endsInsideLiteral: Bool
    }

    /// The text cut into pieces of about `length` at places where a new block starts no
    /// matter what came before: a heading line (`#`), or a line after a blank one that
    /// continues no list, quote, table or indented code, never inside fenced code or a
    /// literal HTML block. A piece that reaches `forcedCutFactor` times `length` without such
    /// a place is cut at the next line (outside fenced code and literal HTML blocks), and a
    /// line longer than that on its own after a space in it.
    func pieces(length: Int = MarkdownSource.pieceLength) -> [Substring] {
        cut(length: length).map(\.text)
    }

    /// What the parser is given, piece by piece (`pieces(length:)`). Each piece is followed by
    /// the link reference definitions (`[label]: address`) its links name, wherever in the
    /// file they are, so a link whose definition is in another piece keeps its text rather
    /// than showing as "[text][label]".
    func parserInputs(length: Int = MarkdownSource.pieceLength) -> [String] {
        let pieces = cut(length: length)
        guard text.utf8.count > length else { return pieces.map { String($0.text) } }
        let definitions = linkDefinitions()
        return pieces.map { Self.withDefinitions($0.text, endsInsideLiteral: $0.endsInsideLiteral, from: definitions) }
    }

    /// `markdown` followed by the link reference definitions of `definitions` that its links
    /// name; as it is when it ends inside fenced code or a literal HTML block, which would
    /// take them for its own text.
    private static func withDefinitions(
        _ markdown: Substring, endsInsideLiteral: Bool, from definitions: [String: String]
    ) -> String {
        guard !definitions.isEmpty, !endsInsideLiteral else { return String(markdown) }
        let used = bracketedLabels(in: markdown).compactMap { definitions[$0] }.sorted()
        guard !used.isEmpty else { return String(markdown) }
        return String(markdown) + "\n\n" + used.joined(separator: "\n") + "\n"
    }

    /// The pieces of the text.
    private func cut(length: Int) -> [Piece] {
        guard text.utf8.count > length else { return [Piece(text: Substring(text), endsInsideLiteral: false)] }
        let utf8 = text.utf8
        let forced = Self.forcedCutFactor * max(length, 4)
        var pieces: [Piece] = []
        var blocks = LiteralBlocks()
        var pieceStart = text.startIndex
        var pieceBytes = 0
        var previousBlank = true
        Self.forEachLine(in: text) { line, next in
            let isOpen = blocks.isOpen
            let lineStart = line.startIndex
            let lineBytes = utf8.distance(from: lineStart, to: next)
            if !isOpen, lineStart > pieceStart, pieceBytes >= length,
               pieceBytes >= forced || Self.startsBlock(line, afterBlank: previousBlank) {
                pieces.append(Piece(text: text[pieceStart..<lineStart], endsInsideLiteral: false))
                pieceStart = lineStart
                pieceBytes = 0
            }
            if !isOpen, lineBytes > forced, !LiteralBlocks.opensBlock(line) {
                // One line longer than a piece may be: cut inside it.
                if lineStart > pieceStart {
                    pieces.append(Piece(text: text[pieceStart..<lineStart], endsInsideLiteral: false))
                    pieceStart = lineStart
                }
                while utf8.distance(from: pieceStart, to: next) > forced {
                    let cut = cutPoint(from: pieceStart, bytes: forced, before: next)
                    pieces.append(Piece(text: text[pieceStart..<cut], endsInsideLiteral: false))
                    pieceStart = cut
                }
                pieceBytes = utf8.distance(from: pieceStart, to: next)
            } else {
                pieceBytes += lineBytes
            }
            blocks.take(line)
            previousBlank = line.allSatisfy { $0 == " " || $0 == "\t" }
        }
        if pieceStart < text.endIndex {
            pieces.append(Piece(text: text[pieceStart...], endsInsideLiteral: blocks.isOpen))
        }
        return pieces
    }

    /// The text's link reference definitions by normalized label, the first of each.
    private func linkDefinitions() -> [String: String] {
        var definitions: [String: String] = [:]
        var blocks = LiteralBlocks()
        var previousBlank = true
        var previousDefinition = false
        Self.forEachLine(in: text) { line, _ in
            // A definition cannot interrupt a paragraph: it follows a blank line or another one.
            if !blocks.isOpen, previousBlank || previousDefinition, let label = Self.definitionLabel(line) {
                if definitions[label] == nil { definitions[label] = String(line) }
                previousDefinition = true
            } else {
                previousDefinition = false
            }
            blocks.take(line)
            previousBlank = line.allSatisfy { $0 == " " || $0 == "\t" }
        }
        return definitions
    }

    /// Where to cut a line too long for one piece: after the last space in the second half of
    /// the `bytes` bytes from `start`, else at that many bytes, on a scalar boundary and
    /// outside a note's marker.
    private func cutPoint(from start: String.Index, bytes: Int, before end: String.Index) -> String.Index {
        let utf8 = text.utf8
        let limit = utf8.index(start, offsetBy: bytes, limitedBy: end) ?? end
        let half = utf8.index(start, offsetBy: bytes / 2, limitedBy: end) ?? end
        var index = limit
        while index > half {
            let before = utf8.index(before: index)
            if utf8[before] == 0x20 { return index }
            index = before
        }
        var cut = limit
        while cut > start, String.Index(cut, within: text.unicodeScalars) == nil { cut = utf8.index(before: cut) }
        guard cut > start else { return limit }
        // A marker is its first character, at most `NoteMarker.maxDigits` digits and its end.
        let scalars = text.unicodeScalars
        var back = cut
        for _ in 0...NoteMarker.maxDigits {
            guard back > start else { break }
            back = scalars.index(before: back)
            let value = scalars[back].value
            if value == UInt32(NoteMarker.end) { break }
            if value == UInt32(NoteMarker.reference) {
                if back > start { cut = back }
                break
            }
        }
        return cut
    }

    private static func startsBlock(_ line: Substring, afterBlank: Bool) -> Bool {
        guard let first = line.first else { return false }
        if first == "#" {
            let hashes = line.prefix { $0 == "#" }.count
            let rest = line.dropFirst(hashes)
            return hashes <= 6 && (rest.isEmpty || rest.first == " " || rest.first == "\t")
        }
        guard afterBlank else { return false }
        // Not indented, and no list marker, quote, table row, HTML or link definition.
        if " \t>|<[-*+=_`~".contains(first) || first.isNumber { return false }
        return true
    }

    // MARK: Link reference definitions

    /// A one-line link reference definition, `[label]: address` with an optional title.
    private static let definitionPattern =
        #"^ {0,3}\[[^\[\]\\]{1,999}\]:[ \t]*(<[^<>\n]*>|[^\s<]\S*)([ \t]+("[^"]*"|'[^']*'|\([^()]*\)))?[ \t]*$"#

    /// The normalized label of the link reference definition `line` is; nil when it is none
    /// (a footnote, `[^1]: …`, is none: the parser does not read footnotes).
    private static func definitionLabel(_ line: Substring) -> String? {
        let indent = line.prefix { $0 == " " }.count
        guard indent <= 3, line.dropFirst(indent).first == "[" else { return nil }
        let body = line.dropFirst(indent + 1)
        guard let close = body.firstIndex(of: "]"), !body.hasPrefix("^"),
              line.range(of: definitionPattern, options: .regularExpression) != nil
        else { return nil }
        let label = normalizedLabel(body[..<close])
        return label.isEmpty ? nil : label
    }

    /// Labels match without regard to case or to how white space runs.
    private static func normalizedLabel(_ label: Substring) -> String {
        label.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    /// Every bracketed text on one line in `text` (`[label]`, without brackets inside),
    /// normalized: the labels its reference links and images may name.
    private static func bracketedLabels(in text: Substring) -> Set<String> {
        var labels: Set<String> = []
        var open: String.Index?
        var index = text.startIndex
        let utf8 = text.utf8
        while index < text.endIndex {
            switch utf8[index] {
            case UInt8(ascii: "["):
                open = utf8.index(after: index)
            case UInt8(ascii: "]"):
                if let start = open, start < index, utf8.distance(from: start, to: index) <= 999 {
                    labels.insert(normalizedLabel(text[start..<index]))
                }
                open = nil
            case 0x0A:
                open = nil
            default:
                break
            }
            index = utf8.index(after: index)
        }
        return labels
    }
}

/// Fenced code and the HTML blocks that blank lines do not end (CommonMark's HTML blocks 1
/// to 5: `<pre>`, `<script>`, `<style>` and `<textarea>`, comments, `<?…?>`, `<!X…>` and
/// CDATA), followed line by line. Their lines are the source's own: never a place to cut a
/// piece, never changed.
struct LiteralBlocks {
    private var fence: (marker: Character, count: Int)?
    /// What ends the open HTML block, lowercased.
    private var htmlEnds: [String]?

    /// A fence or such an HTML block is open: the next line belongs to it.
    var isOpen: Bool { fence != nil || htmlEnds != nil }

    /// Follows one more line (without its line break).
    mutating func take(_ line: Substring) {
        if let ends = htmlEnds {
            let lowered = line.lowercased()
            if ends.contains(where: { lowered.contains($0) }) { htmlEnds = nil }
        } else if let open = fence {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.count >= open.count, trimmed.allSatisfy({ $0 == open.marker }) { fence = nil }
        } else if let opened = Self.fenceOpening(line) {
            fence = opened
        } else if let opened = Self.htmlBlockOpening(line), !opened.ends.contains(where: { opened.rest.contains($0) }) {
            htmlEnds = opened.ends
        }
    }

    /// The line opens fenced code or a literal HTML block.
    static func opensBlock(_ line: Substring) -> Bool {
        fenceOpening(line) != nil || htmlBlockOpening(line) != nil
    }

    /// "```" or "~~~" (three or more) indented at most three spaces.
    private static func fenceOpening(_ line: Substring) -> (Character, Int)? {
        let indent = line.prefix { $0 == " " }.count
        guard indent <= 3 else { return nil }
        let rest = line.dropFirst(indent)
        guard let marker = rest.first, marker == "`" || marker == "~" else { return nil }
        let count = rest.prefix { $0 == marker }.count
        return count >= 3 ? (marker, count) : nil
    }

    private static let rawTextTags = ["pre", "script", "style", "textarea"]

    /// What ends the HTML block `line` opens, and the rest of the line after the opening (both
    /// lowercased); nil when it opens none of the kinds that blank lines do not end.
    private static func htmlBlockOpening(_ line: Substring) -> (ends: [String], rest: String)? {
        let indent = line.prefix { $0 == " " }.count
        guard indent <= 3, line.dropFirst(indent).first == "<" else { return nil }
        let start = line.dropFirst(indent).lowercased()
        func rest(after count: Int) -> String { String(start.dropFirst(count)) }
        if start.hasPrefix("<!--") { return (["-->"], rest(after: 4)) }
        if start.hasPrefix("<![cdata[") { return (["]]>"], rest(after: 9)) }
        if start.hasPrefix("<?") { return (["?>"], rest(after: 2)) }
        if start.hasPrefix("<!"), let letter = start.dropFirst(2).first, letter.isASCII, letter.isLetter {
            return ([">"], rest(after: 2))
        }
        for tag in rawTextTags where start.hasPrefix("<" + tag) {
            let after = start.dropFirst(tag.count + 1)
            guard after.isEmpty || after.first == " " || after.first == "\t" || after.first == ">" else { continue }
            return (rawTextTags.map { "</\($0)>" }, String(after))
        }
        return nil
    }
}
