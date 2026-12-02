import CoreModel
import EPUBImport
import Foundation

/// A whole document in the internal model, before it is cut into chapters
/// (`ChapterSplitter`): what each of the three converters produces.
struct RichDocument: Sendable, Equatable {
    /// Normalized display text (`TextNormalizer`).
    var text: String
    /// As `ChapterContent.StyleRun.stored(_:in:)` leaves them.
    var styleRuns: [ChapterContent.StyleRun]
    var attachments: [ChapterContent.Attachment]
    /// Anchor id -> UTF-16 offset in `text`.
    var anchors: [String: Int]
    /// The document's footnotes and endnotes, by number; `ChapterSplitter` sets each after
    /// the chapter that first refers to it. Every note has at least one reference.
    var notes: [Note] = []

    init(
        text: String, styleRuns: [ChapterContent.StyleRun] = [], attachments: [ChapterContent.Attachment] = [],
        anchors: [String: Int] = [:]
    ) {
        self.text = text
        self.styleRuns = styleRuns
        self.attachments = attachments
        self.anchors = anchors
    }

    init(_ chapter: ChapterTextBuilder.Chapter) {
        self.init(text: chapter.text, styleRuns: chapter.styleRuns, attachments: chapter.attachments, anchors: chapter.anchors)
    }

    init(_ document: HTMLDocument) {
        self.init(
            text: document.text, styleRuns: ChapterContent.StyleRun.stored(document.styleRuns, in: document.text),
            attachments: document.attachments, anchors: document.anchors)
    }

    /// A heading's or a paragraph's text as a title: one line, without attachment placeholders.
    static func title(of text: String) -> String {
        var title = text
        title.removeAll { $0 == ChapterContent.attachmentPlaceholder }
        return TextNormalizer.normalizeLine(title)
    }
}

// MARK: Notes

extension RichDocument {
    /// A footnote or an endnote, as DOCX writes them (`DOCXRenderer`): the text refers to it
    /// by "[n]", raised, and its text follows the chapter that first does.
    struct Note: Sendable, Equatable {
        /// What "[n]" says: notes are numbered through the document in the order of their
        /// first references, footnotes and endnotes in one series.
        var number: Int
        /// UTF-16 ranges in the document's text of its references ("[n]"), in order. A
        /// reference whose mark the text has itself (an RTF custom mark) is empty, where
        /// the note is anchored.
        var references: [Range<Int>]
        /// The note's text: paragraphs, with their runs and attachments, and no notes,
        /// anchors or headings of its own.
        var body: RichDocument
    }

    /// Most notes a document keeps (`RTFNotes`, `MarkdownFootnotes`): what lies beyond is
    /// left as the file has it. Each note costs the converters some fixed work (a parse, a
    /// marker), however short its text; scholarly books have a few thousand.
    static let maxNotes = 20_000
    /// Most references to notes a document keeps (`MarkdownFootnotes`), its notes' own
    /// included: the rest stay as the file writes them. Each costs the converters a marker,
    /// an anchor and a run; a note is rarely referred to more than once or twice.
    static let maxReferences = 5 * maxNotes

    /// A reference's text, and the start of its note's: "[n]". The built-in TTS rules leave
    /// such a bracketed number out of the audio (`BuiltInTTSRules`).
    static func noteLabel(_ number: Int) -> String {
        "[\(number)]"
    }

    /// The references a converter writes into a `ChapterTextBuilder`, remembered as anchors
    /// so their places survive the builder's normalization, then made into the document's
    /// notes (`document(_:bodies:)`).
    struct NoteReferences: Sendable {
        private var anchors: [(id: String, number: Int, length: Int)] = []
        /// False inside a note's own text: a reference there writes its "[n]" and places nothing.
        let isAnchored: Bool

        init(anchored: Bool = true) {
            isAnchored = anchored
        }

        /// Appends the reference to note `number`, "[n]", and returns its range in the
        /// builder's raw text, for the caller to mark (`superscript`, with the kinds of the
        /// text around it).
        mutating func append(_ number: Int, to builder: inout ChapterTextBuilder) -> Range<Int> {
            let label = RichDocument.noteLabel(number)
            anchor(number, length: label.utf16.count, in: &builder)
            let start = builder.rawLength
            builder.append(label)
            return start..<builder.rawLength
        }

        /// A reference whose mark the text has already written (an RTF custom mark): its
        /// place, with nothing appended.
        mutating func place(_ number: Int, in builder: inout ChapterTextBuilder) {
            anchor(number, length: 0, in: &builder)
        }

        private mutating func anchor(_ number: Int, length: Int, in builder: inout ChapterTextBuilder) {
            guard isAnchored else { return }
            // No converter that writes notes has anchors of its own; the character keeps
            // these apart from any all the same.
            let id = "\u{FFF9}note \(anchors.count)"
            anchors.append((id, number, length))
            builder.addAnchor(id)
        }

        /// The document `chapter` is, with a note for every number in `bodies` that the
        /// text refers to (the others are left out), and without the references' anchors.
        func document(_ chapter: ChapterTextBuilder.Chapter, bodies: [Int: RichDocument]) -> RichDocument {
            var document = RichDocument(chapter)
            guard !anchors.isEmpty else { return document }
            var references: [Int: [Range<Int>]] = [:]
            for anchor in anchors {
                guard let offset = document.anchors.removeValue(forKey: anchor.id) else { continue }
                references[anchor.number, default: []].append(offset..<(offset + anchor.length))
            }
            document.notes = references.keys.sorted().compactMap { number in
                guard let body = bodies[number], let ranges = references[number] else { return nil }
                return Note(number: number, references: ranges.sorted { $0.lowerBound < $1.lowerBound }, body: body)
            }
            return document
        }
    }
}

/// The characters a converter puts in a text where a note is referred to (or, for RTF,
/// where a note's text starts), for a parser that would lose the reference to carry through
/// (`RTFNotes`, `MarkdownFootnotes`): an interlinear annotation anchor (U+FFF9) or separator
/// (U+FFFA), a number in hexadecimal digits from the private use area (U+E000 + digit), and
/// an interlinear annotation terminator (U+FFFB). Documents have no use for these, and both
/// the system's RTF reader (in any font) and Foundation's Markdown parser keep them as text.
/// A file that writes them itself can at worst misplace its own notes.
enum NoteMarker {
    static let reference: UInt16 = 0xFFF9
    static let noteStart: UInt16 = 0xFFFA
    static let end: UInt16 = 0xFFFB
    /// Digit 0; 1...15 follow it.
    static let digitZero: UInt16 = 0xE000
    /// Most digits of a number: `RichDocument.maxNotes` takes four.
    static let maxDigits = 5

    /// The marker's characters, as UTF-16 units.
    static func units(_ kind: UInt16, _ number: Int) -> [UInt16] {
        var digits: [UInt16] = []
        var value = max(number, 0)
        repeat {
            digits.insert(digitZero + UInt16(value & 0xF), at: 0)
            value >>= 4
        } while value > 0
        return [kind] + digits + [end]
    }

    /// A reference marker as text.
    static func reference(_ number: Int) -> String {
        String(decoding: units(reference, number), as: UTF16.self)
    }

    /// The number of the marker whose first character (`reference` or `noteStart`) is just
    /// before `start`, and where the marker ends; nil when the units from `start` are no
    /// marker's digits and end.
    static func number(in units: [UInt16], from start: Int) -> (number: Int, end: Int)? {
        var value = 0
        var index = start
        while index < units.count, index - start < maxDigits, units[index] >= digitZero, units[index] <= digitZero + 15 {
            value = value << 4 | Int(units[index] - digitZero)
            index += 1
        }
        guard index > start, index < units.count, units[index] == end else { return nil }
        return (value, index + 1)
    }

    /// What a text holds: its own text, and reference markers.
    enum Piece: Equatable {
        case text(String)
        case reference(Int)
    }

    /// `text` as its text and its reference markers, in order; a marker whose number
    /// `isReference` refuses (no note's: the file's own characters) is text.
    static func pieces(of text: String, where isReference: (Int) -> Bool = { _ in true }) -> [Piece] {
        let units = Array(text.utf16)
        var pieces: [Piece] = []
        var copied = 0
        var index = 0
        while index < units.count {
            if units[index] == reference, let marker = number(in: units, from: index + 1), isReference(marker.number) {
                if index > copied { pieces.append(.text(String(decoding: units[copied..<index], as: UTF16.self))) }
                pieces.append(.reference(marker.number))
                index = marker.end
                copied = index
            } else {
                index += 1
            }
        }
        if copied < units.count { pieces.append(.text(String(decoding: units[copied...], as: UTF16.self))) }
        return pieces
    }

    /// Whether `bytes` hold `needle` anywhere: the quick look for a note's syntax that lets a
    /// book without notes skip the pre-passes (`memmem`: about 40 times faster than
    /// `String.contains` on a long book).
    static func contains(_ needle: String, in bytes: UnsafeRawBufferPointer) -> Bool {
        let pattern = Array(needle.utf8)
        guard let base = bytes.baseAddress, !pattern.isEmpty, bytes.count >= pattern.count else { return false }
        return pattern.withUnsafeBytes { memmem(base, bytes.count, $0.baseAddress, pattern.count) != nil }
    }

    /// `contains(_:in:)` over a string's UTF-8.
    static func contains(_ needle: String, in text: String) -> Bool {
        var text = text
        text.makeContiguousUTF8()
        return text.utf8.withContiguousStorageIfAvailable { contains(needle, in: UnsafeRawBufferPointer($0)) } ?? false
    }

    /// Whether `text` may hold a reference marker.
    static func mayHoldReference(_ text: String) -> Bool {
        text.utf16.contains(reference)
    }

    /// `text` without its reference markers (those `isReference` takes).
    static func removingReferences(from text: String, where isReference: (Int) -> Bool = { _ in true }) -> String {
        pieces(of: text, where: isReference).map { if case .text(let text) = $0 { text } else { "" } }.joined()
    }
}
