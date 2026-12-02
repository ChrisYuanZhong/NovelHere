import CoreModel
import Foundation

/// Writes planned chapters as the internal model, with the document's formatting as style
/// runs (decision 70).
///
/// Only what differs from the document's dominant body style is marked, so a document set
/// all in 11-point dark gray gets no runs for that: bold, italic, underline, strikethrough,
/// color and size are each compared with the value that covers the most body text. Sizes
/// become `textScale` relative to the body's, never inside headings (the reader sets
/// headings in its own sizes, and their runs are compared with their own paragraph style
/// rather than the body's) or notes. Paragraphs keep their alignment when centered or
/// set right and the body's is not (a body set centered throughout is the reader's to
/// align), their quote or box block, and are marked unindented when the body's
/// paragraphs are indented and they are not; so are the lines after a line break, which
/// Word starts without the first-line indent.
///
/// Footnotes and endnotes are appended to the first chapter that refers to them, after a
/// short rule ("———"), in smaller type (`textScale` 0.85), each opening with its mark. They
/// are kept rather than dropped because they are the author's text (a translator's notes,
/// say), and placed at the chapter's end, as EPUB books place theirs, so listening reaches
/// them after the chapter rather than in the middle of a sentence; a chapter cut into parts
/// that run on has them after its last part (`DOCXChapterPlan.Chapter.endsStretch`). Word
/// ties a note to one reference; a note referred to again is not written again, so a file
/// cannot multiply its notes by repeating their references. A reference is "[n]" set as superscript, numbered
/// through the document, footnotes and endnotes in one series: the built-in TTS rules leave
/// such a bracketed number out of the audio (`BuiltInTTSRules`).
struct DOCXRenderer {
    typealias Kind = ChapterContent.StyleRun.Kind

    /// The size of notes, relative to the body.
    static let notesScale = 0.85
    /// The rule between a chapter and its notes.
    static let notesSeparator = "———"

    typealias Alignment = ChapterContent.StyleRun.ParagraphAlignment

    /// The notes a chapter refers to, in the order of their first reference.
    private struct NoteReferences {
        private(set) var keys: [DOCXNoteKey] = []
        private var seen: Set<DOCXNoteKey> = []

        mutating func add(_ key: DOCXNoteKey) {
            if seen.insert(key).inserted { keys.append(key) }
        }
    }

    private let blocks: [DOCXBlock]
    private let notes: [DOCXNoteKey: [DOCXBlock]]
    let baseline: RunStyle
    let bodyIsIndented: Bool
    /// The body's alignment: centered or set right throughout, or nil (the reader's own).
    let bodyAlignment: Alignment?
    private var noteNumbers: [DOCXNoteKey: Int] = [:]
    /// Notes already written, in an earlier chapter.
    private var writtenNotes: Set<DOCXNoteKey> = []
    /// Notes the earlier parts of the stretch being written refer to, for its last part.
    private var stretchNotes = NoteReferences()

    init(blocks: [DOCXBlock], notes: [DOCXNoteKey: [DOCXBlock]]) {
        self.blocks = blocks
        self.notes = notes
        (baseline, bodyIsIndented, bodyAlignment) = Self.dominantStyle(of: blocks)
    }

    /// The look that covers the most body text (headings left out), property by property,
    /// whether most body paragraphs are indented, and the alignment of most body text.
    static func dominantStyle(of blocks: [DOCXBlock]) -> (RunStyle, Bool, Alignment?) {
        var bold: [Bool: Int] = [:], italic: [Bool: Int] = [:], underline: [Bool: Int] = [:], strike: [Bool: Int] = [:]
        var colors: [Int64: Int] = [:], sizes: [Int: Int] = [:], alignments: [String: Int] = [:]
        var indented = 0, unindented = 0
        var lastParagraph = -1
        for block in blocks where block.format.heading == nil {
            for case .text(let text, let style) in block.inlines {
                let weight = text.unicodeScalars.count { !$0.properties.isWhitespace }
                guard weight > 0 else { continue }
                bold[style.bold, default: 0] += weight
                italic[style.italic, default: 0] += weight
                underline[style.underline, default: 0] += weight
                strike[style.strike, default: 0] += weight
                colors[style.color.map(Int64.init) ?? -1, default: 0] += weight
                sizes[style.size ?? -1, default: 0] += weight
                alignments[block.format.alignment?.rawValue ?? "", default: 0] += weight
            }
            if block.paragraph != lastParagraph, block.hasContent {
                lastParagraph = block.paragraph
                if block.format.isIndented { indented += 1 } else { unindented += 1 }
            }
        }
        func dominant<Key: Hashable>(_ counts: [Key: Int], default value: Key) -> Key {
            // Ties go to the plain value, then to the key that prints first, so the result
            // never depends on dictionary order.
            var best = value
            var bestCount = counts[value] ?? 0
            for (key, count) in counts
            where count > bestCount || (count == bestCount && best != value && "\(key)" < "\(best)") {
                best = key
                bestCount = count
            }
            return best
        }
        let color = dominant(colors, default: -1)
        let size = dominant(sizes, default: -1)
        let style = RunStyle(
            bold: dominant(bold, default: false), italic: dominant(italic, default: false),
            underline: dominant(underline, default: false), strike: dominant(strike, default: false),
            color: color < 0 ? nil : UInt32(color), size: size < 0 ? nil : size)
        return (style, indented > unindented, Alignment(rawValue: dominant(alignments, default: "")))
    }

    /// One chapter, and the offsets of its contents entries (in `chapter.entries` order);
    /// nil when it has no text.
    mutating func render(
        _ chapter: DOCXChapterPlan.Chapter, headingLevels: [Int: Int]
    ) -> (content: ChapterContent, entryOffsets: [Int])? {
        var builder = ChapterTextBuilder()
        var openParagraphKinds: [(kind: Kind, start: Int)] = []
        var paragraphEnd = 0
        var chapterNotes = stretchNotes
        stretchNotes = NoteReferences()
        let anchored = Set(chapter.entries.compactMap(\.block))

        func closeParagraphKinds(keeping kept: [Kind]) {
            openParagraphKinds.removeAll { open in
                guard !kept.contains(open.kind) else { return false }
                builder.addRun(open.kind, range: open.start..<paragraphEnd)
                return true
            }
        }

        for index in chapter.blocks {
            let block = blocks[index]
            let headingLevel = headingLevels[index]
            builder.breakParagraph()
            if anchored.contains(index) { builder.addAnchor(Self.anchor(index)) }

            var paragraphKinds: [Kind] = []
            if let alignment = block.format.alignment, alignment != bodyAlignment {
                paragraphKinds.append(.alignment(alignment))
            }
            if headingLevel == nil, bodyIsIndented, !block.format.isIndented || block.isContinuation {
                paragraphKinds.append(.noIndent)
            }
            if let kind = block.format.block { paragraphKinds.append(kind) }
            // Consecutive paragraphs set the same way make one run: one quote block, say.
            closeParagraphKinds(keeping: paragraphKinds)
            for kind in paragraphKinds where !openParagraphKinds.contains(where: { $0.kind == kind }) {
                openParagraphKinds.append((kind, builder.rawLength))
            }

            let start = builder.rawLength
            write(
                block.inlines, into: &builder,
                baseline: headingLevel == nil ? baseline : block.format.styleRun,
                isHeading: headingLevel != nil, note: nil, references: &chapterNotes)
            if let headingLevel { builder.addRun(.heading(level: headingLevel), from: start) }
            paragraphEnd = builder.rawLength
        }
        closeParagraphKinds(keeping: [])

        // Notes first referred to in this stretch; one referred to in an earlier chapter is
        // there. A part before the last passes them on.
        guard chapter.endsStretch else {
            stretchNotes = chapterNotes
            return finish(builder, chapter)
        }
        let newNotes = chapterNotes.keys.filter { notes[$0] != nil && !writtenNotes.contains($0) }
        writtenNotes.formUnion(newNotes)
        if !newNotes.isEmpty {
            builder.breakParagraph()
            let notesStart = builder.rawLength
            builder.append(Self.notesSeparator)
            for key in newNotes {
                guard let number = noteNumbers[key], let noteBlocks = notes[key] else { continue }
                let marked = noteBlocks.contains { $0.inlines.contains { if case .noteMark = $0 { true } else { false } } }
                for (position, block) in noteBlocks.enumerated() {
                    builder.breakParagraph()
                    var inlines = block.inlines
                    // A note without its own mark gets one in front.
                    if !marked, position == 0 { inlines.insert(.noteMark(baseline), at: 0) }
                    var none = NoteReferences()
                    write(inlines, into: &builder, baseline: baseline, isHeading: false, note: number, references: &none)
                }
            }
            builder.addRun(.textScale(Self.notesScale), from: notesStart)
            builder.addRun(.noIndent, from: notesStart)
            builder.breakParagraph()
        }
        return finish(builder, chapter)
    }

    /// The chapter `builder` holds, and its entries' offsets; nil when it has no text.
    private func finish(
        _ builder: ChapterTextBuilder, _ chapter: DOCXChapterPlan.Chapter
    ) -> (content: ChapterContent, entryOffsets: [Int])? {
        let finished = builder.finish()
        guard !finished.text.isEmpty else { return nil }
        let offsets = chapter.entries.map { entry in entry.block.flatMap { finished.anchors[Self.anchor($0)] } ?? 0 }
        let content = ChapterContent(
            title: chapter.title, text: finished.text, styleRuns: finished.styleRuns, attachments: finished.attachments,
            isFrontMatter: chapter.isFrontMatter)
        return (content, offsets)
    }

    private static func anchor(_ block: Int) -> String {
        "docx-\(block)"
    }

    /// A paragraph's inline content, each character kind marked over the stretch it covers.
    /// `note` is the number of the note being written, nil in the body; `references`
    /// collects the notes the text refers to.
    private mutating func write(
        _ inlines: [DOCXBlock.Inline], into builder: inout ChapterTextBuilder, baseline: RunStyle, isHeading: Bool,
        note: Int?, references: inout NoteReferences
    ) {
        var open: [(kind: Kind, start: Int)] = []
        func mark(_ kinds: [Kind]) {
            open.removeAll { run in
                guard !kinds.contains(run.kind) else { return false }
                builder.addRun(run.kind, range: run.start..<builder.rawLength)
                return true
            }
            for kind in kinds where !open.contains(where: { $0.kind == kind }) {
                open.append((kind, builder.rawLength))
            }
        }

        for inline in inlines {
            switch inline {
            case .text(let text, let style):
                mark(Self.kinds(of: style, baseline: baseline, isHeading: isHeading, allowsSize: !isHeading && note == nil))
                builder.append(text)
            case .image(let resource, let alt, let style):
                mark(Self.kinds(of: style, baseline: baseline, isHeading: isHeading, allowsSize: false))
                builder.appendAttachment(resourceName: resource, altText: alt)
            case .noteReference(let key, let custom, let style):
                guard note == nil, notes[key] != nil else { continue }
                let number = noteNumber(key)
                references.add(key)
                guard !custom else { continue }
                mark(Self.kinds(of: style, baseline: baseline, isHeading: isHeading, allowsSize: false) + [.superscript])
                builder.append("[\(number)]")
            case .noteMark(let style):
                guard let note else { continue }
                mark(Self.kinds(of: style, baseline: baseline, isHeading: isHeading, allowsSize: false) + [.superscript])
                builder.append("[\(note)]")
                mark([])
                builder.append(" ")
            }
        }
        mark([])
    }

    private mutating func noteNumber(_ key: DOCXNoteKey) -> Int {
        if let number = noteNumbers[key] { return number }
        let number = noteNumbers.count + 1
        noteNumbers[key] = number
        return number
    }

    /// What marks a run of this look against `baseline`.
    static func kinds(of style: RunStyle, baseline: RunStyle, isHeading: Bool, allowsSize: Bool) -> [Kind] {
        var kinds: [Kind] = []
        // A heading is bold in the reader's own heading style.
        if style.bold, !baseline.bold, !isHeading { kinds.append(.strong) }
        if style.italic, !baseline.italic { kinds.append(.emphasis) }
        if style.underline, !baseline.underline { kinds.append(.underline) }
        if style.strike, !baseline.strike { kinds.append(.strikethrough) }
        switch style.vertical {
        case .superscript: kinds.append(.superscript)
        case .subscript: kinds.append(.subscript)
        case .baseline: break
        }
        if let color = style.color, color != baseline.color { kinds.append(.color(ReaderColor(hex: color))) }
        if allowsSize, let size = style.size, let base = baseline.size, base > 0 {
            let range = ChapterContent.StyleRun.textScaleRange
            let scale = min(max(Double(size) / Double(base), range.lowerBound), range.upperBound)
            // Kept to two decimals, so runs of one size compare equal and merge.
            if abs(scale - 1) >= ChapterContent.StyleRun.textScaleTolerance {
                kinds.append(.textScale((scale * 100).rounded() / 100))
            }
        }
        return kinds
    }
}
