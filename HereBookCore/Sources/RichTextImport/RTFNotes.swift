import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The footnotes and endnotes of an RTF document, which the system's RTF reader drops, mark
/// and text: a note is a `{\footnote …}` group at the place it is referred to (an endnote
/// has `\ftnalt` in it), usually just after the reference mark, `\chftn` (which the reader
/// also drops), in the same group: `{\super \chftn {\footnote \pard {\super \chftn} Text.}}`.
/// A note whose mark the author typed (a custom mark, such as "*") has no `\chftn`; the
/// text shows the mark itself.
///
/// Before the reader (`extract(from:)`), each note group is taken out of the text and a
/// marker left where it was; the notes are set, each after a marker of its own, at the end
/// of the document, where the reader reads them with the document's fonts, colors and
/// styles. A note's group keeps what it inherited at its place that decides how its text is
/// read (`Decoding`): moved without it, its bytes would be read in another code page and the
/// characters after its `\uN` escapes miscounted. After it (`resolve(_:notes:)`), the
/// markers are found in the reader's string: the text before the first note is the
/// document's, the references are given their notes' numbers in the order they come, and
/// each note's text is what lies between its marker and the next. The converter writes a
/// reference as "[n]", raised (`RTFConverter`), and the chapter splitter sets the notes after
/// the chapter that first refers to them.
///
/// The markers are `NoteMarker`s: a reference's where the note's group was, a note start's
/// before each note's text, each numbered by the note's index.
enum RTFNotes {
    /// One note taken out of the text.
    struct Note: Sendable, Equatable {
        /// `\chftn` numbers it, in its own text or just before its group: the text gets its
        /// "[n]". False for a custom mark, which the text has already written.
        var isNumbered: Bool
    }

    /// What a group inherits from the groups around it that decides how the reader reads its
    /// text: the font, whose character set or code page reads its `\'hh` bytes (`\fN`; the
    /// default after `\plain`), and how many fallback characters follow each `\uN` (`\ucN`,
    /// which neither `\plain` nor `\pard` resets). Both last to the end of the group that sets
    /// them. Nothing else a group inherits changes which characters the reader makes
    /// (measured: neither a style's font, `\dbch\afN`, `\langN` nor `\v`).
    struct Decoding: Equatable {
        var fallbackCount = 1
        /// nil for the default font.
        var font: Int?

        /// The control words that set it, and the space that ends them.
        var rtf: String {
            #"\uc"# + String(fallbackCount) + (font.map { #"\f"# + String($0) } ?? "") + " "
        }
    }

    /// Longest note group taken out, in bytes of RTF. A longer one, and every note beyond
    /// `RichDocument.maxNotes`, is left in the text, for the reader to drop as it did before
    /// notes were kept.
    static let maxNoteBytes = 1 << 20

    // MARK: Before the reader

    /// `rtf`, a whole document whose outermost group closes, with its note groups taken out
    /// and set at its end, each after its marker, and the notes in that order; nil when it
    /// has none to take out (the document is then given to the reader as it is).
    static func extract(from rtf: Data) -> (rtf: Data, notes: [Note])? {
        rtf.withUnsafeBytes { raw -> (rtf: Data, notes: [Note])? in
            guard NoteMarker.contains(#"\footnote"#, in: raw) else { return nil }
            return extract(raw.bindMemory(to: UInt8.self))
        }
    }

    private static func extract(_ bytes: UnsafeBufferPointer<UInt8>) -> (rtf: Data, notes: [Note])? {
        var output = Data()
        var notesRTF = Data()
        var notes: [Note] = []
        var copied = 0
        var depth = 0
        /// A `\chftn` in the text, and no text since: the next note's number goes there.
        var pendingMark = false
        /// The note group being read: its "{", the depth inside it, where its content starts,
        /// whether a mark came just before it, whether it has its own, and what it inherited.
        var open: (start: Int, depth: Int, content: Int, markBefore: Bool, hasMark: Bool, decoding: Decoding)?
        /// The state of the group being read, and of the groups around it.
        var decoding = Decoding()
        var enclosing: [Decoding] = []
        var index = 0
        while index < bytes.count {
            switch bytes[index] {
            case UInt8(ascii: "{"):
                depth += 1
                enclosing.append(decoding)
                if open == nil, notes.count < RichDocument.maxNotes, let content = noteContent(after: index, in: bytes) {
                    open = (index, depth, content, pendingMark, false, decoding)
                    pendingMark = false
                    index = content
                    continue
                }
                index += 1
            case UInt8(ascii: "}"):
                depth -= 1
                decoding = enclosing.popLast() ?? Decoding()
                if let note = open, depth < note.depth {
                    open = nil
                    if index - note.content <= maxNoteBytes {
                        append(bytes[copied..<note.start], to: &output)
                        output.append(marker(NoteMarker.reference, index: notes.count))
                        notesRTF.append(contentsOf: Array(#"\par\pard\plain"#.utf8))
                        notesRTF.append(marker(NoteMarker.noteStart, index: notes.count))
                        notesRTF.append(UInt8(ascii: "{"))
                        notesRTF.append(contentsOf: Array(note.decoding.rtf.utf8))
                        append(bytes[note.content..<index], to: &notesRTF)
                        notesRTF.append(UInt8(ascii: "}"))
                        notes.append(Note(isNumbered: note.markBefore || note.hasMark))
                        copied = index + 1
                    }
                } else if depth == 0 {
                    // The document's outermost group closes: the notes go just inside it.
                    guard !notes.isEmpty else { return nil }
                    append(bytes[copied..<index], to: &output)
                    output.append(notesRTF)
                    append(bytes[index..<bytes.count], to: &output)
                    return (output, notes)
                }
                index += 1
            case UInt8(ascii: "\\"):
                let control = RTFInput.control(at: index + 1, in: bytes)
                if RTFInput.isWord(control.word, "uc", in: bytes) {
                    decoding.fallbackCount = control.parameter
                } else if RTFInput.isWord(control.word, "f", in: bytes) {
                    decoding.font = control.parameter
                } else if RTFInput.isWord(control.word, "plain", in: bytes) {
                    decoding.font = nil
                } else if RTFInput.isWord(control.word, "chftn", in: bytes) {
                    if open != nil { open?.hasMark = true } else { pendingMark = true }
                } else if open == nil, writesText(control, in: bytes) {
                    pendingMark = false
                }
                index = control.end
            case 0x20, 0x09, 0x0A, 0x0D:
                index += 1
            default:
                if open == nil { pendingMark = false }
                index += 1
            }
        }
        // The outermost group never closed (the data of a `\bin` ran to the end): the reader
        // is given the document as it is.
        return nil
    }

    /// Where the content of the note group opening at `brace` starts: after `\footnote` (or
    /// `\*\footnote`) and its delimiting space; nil when the group is no note.
    private static func noteContent(after brace: Int, in bytes: UnsafeBufferPointer<UInt8>) -> Int? {
        var index = brace + 1
        func skipLineBreaks() {
            while index < bytes.count, bytes[index] == 0x0A || bytes[index] == 0x0D { index += 1 }
        }
        skipLineBreaks()
        if index + 1 < bytes.count, bytes[index] == UInt8(ascii: "\\"), bytes[index + 1] == UInt8(ascii: "*") {
            index += 2
            skipLineBreaks()
        }
        guard index < bytes.count, bytes[index] == UInt8(ascii: "\\") else { return nil }
        let control = RTFInput.control(at: index + 1, in: bytes)
        return RTFInput.isWord(control.word, "footnote", in: bytes) ? control.end : nil
    }

    /// The control words and symbols that put a character in the text.
    private static let textWords: [StaticString] = [
        "u", "par", "line", "tab", "cell", "row", "page", "sect", "emdash", "endash", "bullet", "lquote", "rquote",
        "ldblquote", "rdblquote", "emspace", "enspace", "qmspace",
    ]

    private static func writesText(_ control: RTFInput.Control, in bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        if let symbol = control.symbol { return symbol != UInt8(ascii: "*") && symbol != 0x0A && symbol != 0x0D }
        return textWords.contains { RTFInput.isWord(control.word, $0, in: bytes) }
    }

    /// A marker as RTF: in a group of its own, so its `\uc1` (one fallback character after
    /// each `\uN`) does not reach the text around it.
    private static func marker(_ kind: UInt16, index: Int) -> Data {
        var rtf = #"{\uc1"#
        for unit in NoteMarker.units(kind, index) {
            rtf += #"\u"# + String(Int(Int16(bitPattern: unit))) + "?"
        }
        return Data((rtf + "}").utf8)
    }

    private static func append(_ slice: Slice<UnsafeBufferPointer<UInt8>>, to data: inout Data) {
        data.append(UnsafeBufferPointer(rebasing: slice))
    }

    // MARK: After the reader

    /// The reader's string taken apart: the document's own text, its references, and the
    /// notes' texts.
    struct Resolved {
        /// The text before the first note, its references' markers carrying
        /// `RTFConverter.noteReferenceKey` (their index in `references`).
        var body: NSAttributedString
        var references: [RTFConverter.NoteReference]
        /// Note number -> its text, for every note the text refers to.
        var notes: [Int: NSAttributedString]
    }

    /// Finds the markers `extract(from:)` left in the reader's string. Notes are numbered in
    /// the order of their references; a note never referred to (its reference was in
    /// something the reader drops, such as a page header) is left out.
    static func resolve(_ string: NSAttributedString, notes: [Note]) -> Resolved {
        guard !notes.isEmpty else { return Resolved(body: string, references: [], notes: [:]) }
        let units = Array(string.string.utf16)
        var references: [(range: Range<Int>, note: Int)] = []
        var starts: [(range: Range<Int>, note: Int)] = []
        var index = 0
        while index < units.count {
            let unit = units[index]
            if unit == NoteMarker.reference || unit == NoteMarker.noteStart,
               let (note, end) = NoteMarker.number(in: units, from: index + 1), note < notes.count {
                if unit == NoteMarker.reference { references.append((index..<end, note)) } else { starts.append((index..<end, note)) }
                index = end
            } else {
                index += 1
            }
        }

        // The notes are the last markers of their kind, in order: walking back, each one
        // taken is before the one taken after it.
        var taken: [(range: Range<Int>, note: Int)] = []
        var limit = notes.count
        for start in starts.reversed() where start.note < limit {
            taken.append(start)
            limit = start.note
        }
        taken.reverse()
        let bodyEnd = taken.first?.range.lowerBound ?? units.count
        var noteRanges: [Int: NSRange] = [:]
        for (position, start) in taken.enumerated() {
            let end = position + 1 < taken.count ? taken[position + 1].range.lowerBound : units.count
            noteRanges[start.note] = NSRange(location: start.range.upperBound, length: end - start.range.upperBound)
        }

        let body = NSMutableAttributedString(attributedString: string.attributedSubstring(from: NSRange(location: 0, length: bodyEnd)))
        var resolved: [RTFConverter.NoteReference] = []
        var numbers: [Int: Int] = [:]
        var texts: [Int: NSAttributedString] = [:]
        for reference in references where reference.range.upperBound <= bodyEnd {
            var number: Int?
            if let range = noteRanges[reference.note] {
                if let known = numbers[reference.note] {
                    number = known
                } else {
                    let next = numbers.count + 1
                    numbers[reference.note] = next
                    texts[next] = string.attributedSubstring(from: range)
                    number = next
                }
            }
            body.addAttribute(
                RTFConverter.noteReferenceKey, value: resolved.count,
                range: NSRange(location: reference.range.lowerBound, length: reference.range.count))
            resolved.append(RTFConverter.NoteReference(number: number, writesMark: notes[reference.note].isNumbered))
        }
        return Resolved(body: body, references: resolved, notes: texts)
    }
}
