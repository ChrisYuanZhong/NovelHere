import CoreModel
import Foundation
import TXTImport
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Turns the attributed string the system's RTF reader makes into a whole document in the
/// internal model (`RichDocument`), keeping the book's formatting (decision 70) where it
/// differs from the document's body text:
///
/// - The body is what most of the text is set in: its size, color, weight and slant, and
///   the first-line and leading indents of most paragraphs. Nothing is marked for text in
///   the body's style, so a document set entirely in dark gray 11 pt has no runs.
/// - Bold and italic font traits are `strong` and `emphasis`; foreground colors other than
///   the body's are `color`; sizes other than the body's are `textScale` (clamped, never in
///   headings, nor on raised or lowered text, which the reader already sets smaller);
///   underline, strikethrough, superscript and subscript (the reader's superscript
///   attribute, else the baseline offset) are kept.
/// - Centered and right-aligned paragraphs are `alignment`; a paragraph set flush in a body
///   whose paragraphs are indented is `noIndent`; a paragraph indented from the leading edge
///   well beyond the body (and not a list item) is a `block(.quote)`.
/// - Headings: a short paragraph set markedly larger than the body, ranked by size, or a
///   bold one that TXTImport's chapter rules take for a heading, ranked below those.
/// - List items get their marker ("•", "1.") back: the reader keeps lists as paragraph
///   attributes and leaves the markers out of the text.
/// - A line break inside a paragraph (`\line`, which the reader makes U+2028) ends a line of
///   the text but not the paragraph: the paragraph's style, heading and list item go on
///   across it.
/// - Footnotes and endnotes (`RTFNotes`): a reference is "[n]", raised, with the kinds of the
///   text around it (nothing for a custom mark, which the text has already written), and
///   takes no part in finding the body's style or headings; a note's text keeps what differs
///   from the body in its characters (no sizes: notes have their own, nor paragraph kinds).
///
/// Images (the reader's attachments) are not kept in this version.
struct RTFConverter {
    /// A reference to a note in the reader's string (`RTFNotes.resolve`): the note's number
    /// (nil for a marker of a note that is not there, which is dropped), and whether the
    /// text gets its "[n]" (false for a custom mark).
    struct NoteReference: Sendable, Equatable {
        var number: Int?
        var writesMark: Bool
    }

    /// The attribute `RTFNotes.resolve` gives each reference's marker: its index in the
    /// references.
    static let noteReferenceKey = NSAttributedString.Key("com.chriszhong.herebook.noteReference")

    /// A paragraph this much larger than the body (or more) may be a heading.
    static let headingScale = 1.15
    /// Longest paragraph, in UTF-16 units, taken for a heading by its size.
    static let maxHeadingLength = 100
    /// A paragraph indented from the leading edge by this much more than the body (points)
    /// is set off as a quotation.
    static let quoteIndent: CGFloat = 18
    /// The body's first-line indent counts when it is at least this (points).
    static let minimumBodyIndent: CGFloat = 2

    /// One stretch of the string with the same attributes, as far as the importer cares.
    private struct Run {
        var range: Range<Int>
        var size: Double?
        var isBold = false
        var isItalic = false
        /// 0xRRGGBB; nil for the reader's default (black).
        var color: UInt32?
        var isUnderlined = false
        var isStruckThrough = false
        /// 1 raised, -1 lowered, 0 on the baseline.
        var script = 0
        /// A note reference's marker: its index in `references`.
        var noteReference: Int?
    }

    private struct Paragraph {
        var range: Range<Int>
        /// (part of the paragraph, index of its run)
        var segments: [(range: Range<Int>, run: Int)] = []
        /// UTF-16 units that are not whitespace.
        var weight = 0
        var size: Double?
        var isAllBold = false
        var alignment: NSTextAlignment = .natural
        var isRightToLeft = false
        var firstLineIndent: CGFloat = 0
        var headIndent: CGFloat = 0
        var listMarker: String?
        var headingLevel: Int?
        var hasNoteReference = false
    }

    private let units: [UInt16]
    private var runs: [Run] = []
    private var paragraphs: [Paragraph] = []
    private var references: [NoteReference] = []

    private var bodySize: Double?
    private var bodyColor: UInt32 = 0
    private var bodyIsBold = false
    private var bodyIsItalic = false
    private var bodyFirstLineIndent: CGFloat = 0
    private var bodyHeadIndent: CGFloat = 0

    /// - Parameters:
    ///   - references: what the string's note markers are (`RTFNotes.Resolved`).
    ///   - notes: note number -> the note's text.
    /// - Throws: `BookImportError.malformed` when the string and the notes have more than
    ///   `maxRuns` runs.
    static func convert(
        _ string: NSAttributedString, rules: HeadingRules, maxRuns: Int = .max, references: [NoteReference] = [],
        notes: [Int: NSAttributedString] = [:]
    ) throws -> RichDocument {
        var converter = Self(units: Array(string.string.utf16))
        converter.references = references
        guard converter.readRuns(of: string, limit: maxRuns) else {
            throw BookImportError.malformed("more than \(maxRuns) runs of formatting")
        }
        converter.readParagraphs(of: string)
        converter.findBodyStyle()
        converter.findHeadings(rules: rules)
        var bodies: [Int: RichDocument] = [:]
        var runsLeft = maxRuns - converter.runs.count
        for (number, note) in notes.sorted(by: { $0.key < $1.key }) {
            var noteConverter = Self(units: Array(note.string.utf16))
            guard noteConverter.readRuns(of: note, limit: runsLeft) else {
                throw BookImportError.malformed("more than \(maxRuns) runs of formatting")
            }
            runsLeft -= noteConverter.runs.count
            noteConverter.readParagraphs(of: note)
            noteConverter.takeBodyStyle(of: converter)
            bodies[number] = noteConverter.buildNote()
        }
        return converter.build(notes: bodies)
    }

    private init(units: [UInt16]) {
        self.units = units
    }

    // MARK: Reading the attributes

    private static let superscriptKey = NSAttributedString.Key("NSSuperScript")

    /// False, with the runs read so far, when there are more than `limit`.
    private mutating func readRuns(of string: NSAttributedString, limit: Int) -> Bool {
        let whole = NSRange(location: 0, length: string.length)
        var runs: [Run] = []
        var isWithinLimit = true
        string.enumerateAttributes(in: whole, options: .longestEffectiveRangeNotRequired) { attributes, range, stop in
            guard runs.count < limit else {
                isWithinLimit = false
                stop.pointee = true
                return
            }
            guard let bounds = Range(range) else { return }
            var run = Run(range: bounds)
            if let font = attributes[.font] as? PlatformFont {
                run.size = Double(font.pointSize)
                run.isBold = font.isBold
                run.isItalic = font.isItalic
            }
            if let color = attributes[.foregroundColor] as? PlatformColor {
                run.color = PlatformText.rgb(of: color)
            }
            run.noteReference = attributes[Self.noteReferenceKey] as? Int
            run.isUnderlined = (attributes[.underlineStyle] as? NSNumber).map { $0.intValue != 0 } ?? false
            run.isStruckThrough = (attributes[.strikethroughStyle] as? NSNumber).map { $0.intValue != 0 } ?? false
            if let superscript = (attributes[Self.superscriptKey] as? NSNumber)?.intValue, superscript != 0 {
                run.script = superscript > 0 ? 1 : -1
            } else if let offset = (attributes[.baselineOffset] as? NSNumber)?.doubleValue, offset != 0, offset.isFinite {
                run.script = offset > 0 ? 1 : -1
            }
            runs.append(run)
        }
        self.runs = runs.sorted { $0.range.lowerBound < $1.range.lowerBound }
        return isWithinLimit
    }

    private static func isLineBreak(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029: true
        default: false
        }
    }

    /// A line break that ends a paragraph: not U+2028 or U+000B, a line break inside one.
    private static func isParagraphEnd(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x0A, 0x0C, 0x0D, 0x85, 0x2029: true
        default: false
        }
    }

    private static func isWhitespace(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x09, 0x20, 0xA0, 0x3000, 0xFFFC: true
        default: isLineBreak(unit)
        }
    }

    private mutating func readParagraphs(of string: NSAttributedString) {
        var ranges: [Range<Int>] = []
        var start = 0
        for index in 0...units.count where index == units.count || Self.isParagraphEnd(units[index]) {
            if index > start { ranges.append(start..<index) }
            start = index + 1
        }

        var listCounts: [ObjectIdentifier: Int] = [:]
        var runIndex = 0
        paragraphs.reserveCapacity(ranges.count)
        for range in ranges {
            var paragraph = Paragraph(range: range)
            while runIndex < runs.count, runs[runIndex].range.upperBound <= range.lowerBound { runIndex += 1 }
            var index = runIndex
            var sizeWeights: [Double: Int] = [:]
            var boldWeight = 0
            while index < runs.count, runs[index].range.lowerBound < range.upperBound {
                let segment = max(runs[index].range.lowerBound, range.lowerBound)..<min(runs[index].range.upperBound, range.upperBound)
                if !segment.isEmpty {
                    paragraph.segments.append((segment, index))
                    paragraph.hasNoteReference = paragraph.hasNoteReference || runs[index].noteReference != nil
                    // A reference's marker is no text of the paragraph's.
                    let weight = runs[index].noteReference != nil
                        ? 0 : segment.reduce(0) { $0 + (Self.isWhitespace(units[$1]) ? 0 : 1) }
                    paragraph.weight += weight
                    if let size = runs[index].size { sizeWeights[Self.rounded(size), default: 0] += weight }
                    if runs[index].isBold { boldWeight += weight }
                }
                index += 1
            }
            paragraph.size = Self.mostWeighted(sizeWeights)
            paragraph.isAllBold = paragraph.weight > 0 && boldWeight == paragraph.weight

            if let style = string.attribute(.paragraphStyle, at: range.lowerBound, effectiveRange: nil) as? NSParagraphStyle {
                paragraph.alignment = style.alignment
                paragraph.isRightToLeft = style.baseWritingDirection == .rightToLeft
                paragraph.firstLineIndent = style.firstLineHeadIndent - style.headIndent
                paragraph.headIndent = style.headIndent
                if let list = style.textLists.last {
                    let key = ObjectIdentifier(list)
                    let number = listCounts[key].map { $0 + 1 } ?? list.startingItemNumber
                    listCounts[key] = number
                    let marker = TextNormalizer.normalizeLine(list.marker(forItemNumber: number))
                    paragraph.listMarker = marker.isEmpty ? "•" : marker
                }
            }
            paragraphs.append(paragraph)
        }
    }

    // MARK: The body's style

    /// Sizes are compared to the half point.
    private static func rounded(_ size: Double) -> Double {
        (size * 2).rounded() / 2
    }

    /// The key with the most weight; ties go to the smaller key, so the answer never depends
    /// on dictionary order.
    private static func mostWeighted<Key: Comparable>(_ weights: [Key: Int]) -> Key? {
        weights.max { a, b in a.value != b.value ? a.value < b.value : a.key > b.key }?.key
    }

    private mutating func findBodyStyle() {
        var sizes: [Double: Int] = [:]
        var colors: [UInt32: Int] = [:]
        var bold = 0, italic = 0, total = 0
        for paragraph in paragraphs {
            for segment in paragraph.segments {
                let run = runs[segment.run]
                guard run.noteReference == nil else { continue }
                let weight = segment.range.reduce(0) { $0 + (Self.isWhitespace(units[$1]) ? 0 : 1) }
                guard weight > 0 else { continue }
                total += weight
                if let size = run.size { sizes[Self.rounded(size), default: 0] += weight }
                colors[run.color ?? 0, default: 0] += weight
                if run.isBold { bold += weight }
                if run.isItalic { italic += weight }
            }
        }
        bodySize = Self.mostWeighted(sizes)
        bodyColor = Self.mostWeighted(colors) ?? 0
        bodyIsBold = bold * 2 > total
        bodyIsItalic = italic * 2 > total

        var firstLineIndents: [CGFloat: Int] = [:]
        var headIndents: [CGFloat: Int] = [:]
        for paragraph in paragraphs where paragraph.weight > 0 {
            firstLineIndents[paragraph.firstLineIndent.rounded(), default: 0] += paragraph.weight
            headIndents[paragraph.headIndent.rounded(), default: 0] += paragraph.weight
        }
        bodyFirstLineIndent = Self.mostWeighted(firstLineIndents) ?? 0
        bodyHeadIndent = Self.mostWeighted(headIndents) ?? 0
    }

    // MARK: Headings

    private mutating func findHeadings(rules: HeadingRules) {
        var sizeHeadings: [(paragraph: Int, size: Double)] = []
        var ruleHeadings: [(paragraph: Int, kind: ChapterRule.Kind)] = []
        for (index, paragraph) in paragraphs.enumerated() where paragraph.weight > 0 {
            // The cheap tests first: most paragraphs are body text, and are never made into strings here.
            let isLarger = bodySize.map { $0 > 0 && (paragraph.size ?? 0) >= $0 * Self.headingScale } ?? false
            let isBoldLine = paragraph.isAllBold && !bodyIsBold && paragraph.weight <= rules.maxTitleLength
            guard isLarger || isBoldLine, paragraph.range.count <= 4 * Self.maxHeadingLength else { continue }
            let text = RichDocument.title(of: text(of: paragraph))
            guard SpeakableText.hasSpeakableContent(text) else { continue }
            if isLarger, let size = paragraph.size, text.utf16.count <= Self.maxHeadingLength {
                sizeHeadings.append((index, size))
            } else if isBoldLine, let kind = rules.kind(of: text) {
                ruleHeadings.append((index, kind))
            }
        }
        // Larger is higher; levels 1...5 by size, the bold headings below them.
        let sizes = Set(sizeHeadings.map(\.size)).sorted(by: >)
        let rank = Dictionary(uniqueKeysWithValues: sizes.enumerated().map { ($1, $0) })
        for heading in sizeHeadings {
            paragraphs[heading.paragraph].headingLevel = min((rank[heading.size] ?? 0) + 1, 5)
        }
        let base = min(sizes.count + 1, 6)
        let nested = ruleHeadings.contains { $0.kind == .volume } && ruleHeadings.contains { $0.kind == .chapter }
        for heading in ruleHeadings {
            paragraphs[heading.paragraph].headingLevel = nested && heading.kind == .chapter ? min(base + 1, 6) : base
        }
    }

    /// A paragraph's text, without its note references' markers.
    private func text(of paragraph: Paragraph) -> String {
        guard paragraph.hasNoteReference else { return String(decoding: units[paragraph.range], as: UTF16.self) }
        var text: [UInt16] = []
        for segment in paragraph.segments where runs[segment.run].noteReference == nil { text += units[segment.range] }
        return String(decoding: text, as: UTF16.self)
    }

    // MARK: Building

    /// - Parameter notes: note number -> the note's text (`buildNote()`).
    private func build(notes: [Int: RichDocument]) -> RichDocument {
        var builder = ChapterTextBuilder()
        var merger = RunMerger()
        var noteReferences = RichDocument.NoteReferences()
        /// The reader may give one marker as several runs; it is written once.
        var written: Set<Int> = []
        for paragraph in paragraphs {
            let start = builder.rawLength
            if let marker = paragraph.listMarker { builder.append(marker + " ") }
            let isHeading = paragraph.headingLevel != nil
            for segment in paragraph.segments {
                let run = runs[segment.run]
                if let reference = run.noteReference {
                    guard written.insert(reference).inserted, references.indices.contains(reference),
                          let number = references[reference].number
                    else { continue }
                    guard references[reference].writesMark else {
                        noteReferences.place(number, in: &builder)
                        continue
                    }
                    let range = noteReferences.append(number, to: &builder)
                    var kinds = inlineKinds(of: run, isHeading: isHeading, allowsSize: false)
                    if !kinds.contains(.superscript) { kinds.append(.superscript) }
                    for kind in kinds { merger.mark(kind, range, in: &builder) }
                    continue
                }
                let from = builder.rawLength
                builder.append(String(decoding: units[segment.range], as: UTF16.self))
                let range = from..<builder.rawLength
                for kind in inlineKinds(of: run, isHeading: isHeading) { merger.mark(kind, range, in: &builder) }
            }
            let end = builder.rawLength
            for kind in paragraphKinds(of: paragraph) { builder.addRun(kind, range: start..<end) }
            builder.breakParagraph()
        }
        merger.flush(into: &builder)
        return noteReferences.document(builder.finish(), bodies: notes)
    }

    /// The body's style found by `converter` (another string's: the document's own, for a note).
    private mutating func takeBodyStyle(of converter: RTFConverter) {
        bodySize = converter.bodySize
        bodyColor = converter.bodyColor
        bodyIsBold = converter.bodyIsBold
        bodyIsItalic = converter.bodyIsItalic
        bodyFirstLineIndent = converter.bodyFirstLineIndent
        bodyHeadIndent = converter.bodyHeadIndent
    }

    /// A note's text: its paragraphs (list items with their markers) and what differs from
    /// the body in their characters.
    private func buildNote() -> RichDocument {
        var builder = ChapterTextBuilder()
        var merger = RunMerger()
        for paragraph in paragraphs {
            if let marker = paragraph.listMarker { builder.append(marker + " ") }
            for segment in paragraph.segments where runs[segment.run].noteReference == nil {
                let from = builder.rawLength
                builder.append(String(decoding: units[segment.range], as: UTF16.self))
                let range = from..<builder.rawLength
                for kind in inlineKinds(of: runs[segment.run], isHeading: false, allowsSize: false) {
                    merger.mark(kind, range, in: &builder)
                }
            }
            builder.breakParagraph()
        }
        merger.flush(into: &builder)
        return RichDocument(builder.finish())
    }

    private func inlineKinds(of run: Run, isHeading: Bool, allowsSize: Bool = true) -> [ChapterContent.StyleRun.Kind] {
        var kinds: [ChapterContent.StyleRun.Kind] = []
        if run.isBold, !bodyIsBold, !isHeading { kinds.append(.strong) }
        if run.isItalic, !bodyIsItalic { kinds.append(.emphasis) }
        let color = run.color ?? 0
        if color != bodyColor { kinds.append(.color(ReaderColor(hex: color))) }
        if allowsSize, !isHeading, run.script == 0, let size = run.size, let bodySize, bodySize > 0,
           let scale = Self.textScale(size / bodySize) {
            kinds.append(.textScale(scale))
        }
        if run.isUnderlined { kinds.append(.underline) }
        if run.isStruckThrough { kinds.append(.strikethrough) }
        if run.script > 0 { kinds.append(.superscript) }
        if run.script < 0 { kinds.append(.subscript) }
        return kinds
    }

    /// A size relative to the body as a run keeps it: clamped, to the hundredth; nil within
    /// the tolerance of the body's size.
    static func textScale(_ ratio: Double) -> Double? {
        guard ratio.isFinite, ratio > 0 else { return nil }
        let range = ChapterContent.StyleRun.textScaleRange
        let clamped = min(max(ratio, range.lowerBound), range.upperBound)
        guard abs(clamped - 1) > ChapterContent.StyleRun.textScaleTolerance else { return nil }
        return (clamped * 100).rounded() / 100
    }

    private func paragraphKinds(of paragraph: Paragraph) -> [ChapterContent.StyleRun.Kind] {
        var kinds: [ChapterContent.StyleRun.Kind] = []
        if let level = paragraph.headingLevel { kinds.append(.heading(level: level)) }
        switch paragraph.alignment {
        case .center:
            kinds.append(.alignment(.center))
        case .right where !paragraph.isRightToLeft, .left where paragraph.isRightToLeft:
            kinds.append(.alignment(.trailing))
        default:
            break
        }
        guard paragraph.headingLevel == nil else { return kinds }
        if bodyFirstLineIndent >= Self.minimumBodyIndent, paragraph.firstLineIndent.rounded() < bodyFirstLineIndent / 2 {
            kinds.append(.noIndent)
        }
        if paragraph.listMarker == nil, paragraph.headIndent.rounded() >= bodyHeadIndent + Self.quoteIndent {
            kinds.append(.block(.quote, accent: nil))
        }
        return kinds
    }
}
