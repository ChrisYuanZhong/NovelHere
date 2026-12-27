import CoreModel
import Foundation

/// A paragraph of a PDF's text once its lines are joined again.
struct PDFParagraph: Sendable, Equatable {
    /// Normalized (`TextNormalizer`): trimmed, spaces collapsed, NFC, no line breaks, never empty.
    var text: String
    /// Inline and alignment runs (UTF-16 in `text`), merged and sorted; no heading run.
    var runs: [ChapterContent.StyleRun]
    /// A heading's size (to the half point): its rank among the book's heading sizes is
    /// its level.
    var headingSize: Double?
    /// A complete OCR row matching a chapter or numbered section pattern.
    var scannedHeading = false
    var printedLink: PrintedLink?
    /// UTF-16 length of `text`.
    var length: Int
}

/// Joins a book's lines into paragraphs (decision 71).
///
/// A new paragraph starts:
/// - around a recognized text row matching a chapter rule, regardless of its width;
/// - at a heading (a line markedly larger than the body) and after it; consecutive heading
///   lines of one size close together are one heading;
/// - at and after a centered or right-aligned line;
/// - after a vertical gap clearly larger than the usual space between lines;
/// - at a line that starts indented from its column's left edge (a run of equally indented
///   full lines is one set-off block, not a paragraph a line);
/// - after a line that ends short of its column's right edge by more than the next line's
///   first word would have needed (so ragged-right text still joins);
/// - at a line that opens a list item with a bullet ("•"), or with a number or letter
///   ("2.", "(b)") after a list item or a line ending in a colon;
/// - where the caller says (a chapter starts).
///
/// A set-off block (a quotation set in from both sides) stays whole with its short last
/// line and a first line indented further, and is marked as a quote block (decision 70).
/// A list item's lines set in to where its text starts (a hanging indent) continue it.
/// Footnotes at the foot of a page (`footnotesStart`) come after the paragraph open above
/// them has ended, which may be on the next page, so a sentence running over the page
/// break stays whole.
///
/// Otherwise lines join: with nothing between CJK characters, with one space between
/// words, and with an end-of-line hyphen taken out where it split a word
/// (`Dehyphenator`); a hyphen before a digit stays, with no space ("mid-1990s"). A line
/// beside a drop cap is no indented paragraph start, and the cap joins the rest of its word.
struct Reflow {
    /// Markedly larger than the body: a heading.
    static let headingRatio = 1.2
    /// Longer than this, a run of large lines is body text set large, not a heading.
    static let maxHeadingLength = 200
    /// A line at least this many times the body's size holding one letter is a drop cap.
    static let dropCapRatio = 2.0
    /// A gap this share of a line's pitch beyond the usual one separates paragraphs.
    static let paragraphGapShare = 0.35
    /// Points by which a gap must exceed the paragraph gap (`paragraphGapShare`) to count,
    /// so the rounding of line boxes breaks no paragraph.
    static let gapTolerance = 0.5
    /// Points by which two edges (line starts, line ends, two insets) may differ and still
    /// line up: line boxes are rounded and set a little apart.
    static let edgeTolerance = 1.5
    /// A paragraph this long ends at the next line that ends a sentence; twice this long, at
    /// the next line. A file with no paragraph cues would otherwise be one paragraph.
    static let longParagraph = 20_000

    struct Result: Sendable {
        var paragraphs: [PDFParagraph]
        /// Per paragraph, the ordinal of its first line.
        var firstLines: [Int]
        /// Line ordinal -> paragraph index and UTF-16 offset in its normalized text.
        var targets: [Int: (paragraph: Int, offset: Int)]
    }

    enum Kind: Equatable {
        case body
        /// The size, to the half point.
        case heading(Double)
        case dropCap
    }

    enum Alignment: Equatable {
        case none, center, trailing
    }

    /// One line with what the rules need to know about it.
    struct Placed {
        var line: PDFTextLine
        var page: Int
        var column: PageLayout.Column
        var layout: PageLayout
        var kind: Kind
        var alignment: Alignment
        var em: Double
        var recognized = false
        var startsHeading = false
    }

    let profile: BodyProfile
    let dehyphenator: Dehyphenator
    var printedLinks: [Int: PrintedLink] = [:]

    // MARK: Running

    /// - Parameters:
    ///   - pages: the body lines of each page, in reading order (headers and footers gone).
    ///   - layouts: one per page.
    ///   - breaksBefore: line ordinals (counted over all pages' lines in order) that start
    ///     a paragraph whatever the rules say.
    ///   - targets: line ordinals whose place in the text is wanted.
    /// - Throws: `CancellationError` when the task is canceled (checked page by page).
    func run(pages: [PDFPageText], layouts: [PageLayout], breaksBefore: Set<Int> = [], targets: Set<Int> = []) throws -> Result {
        var result = Result(paragraphs: [], firstLines: [], targets: [:])
        var draft: Draft?
        var pendingTargets: [Int] = []
        var ordinal = 0

        func finish() {
            guard let finished = draft else { return }
            draft = nil
            guard let paragraph = finished.paragraph(profile: profile) else {
                // Nothing left once normalized: its targets go to the next paragraph's start.
                pendingTargets += finished.targets.map(\.ordinal)
                return
            }
            let index = result.paragraphs.count
            for ordinal in pendingTargets { result.targets[ordinal] = (index, 0) }
            pendingTargets = []
            for target in finished.targets {
                result.targets[target.ordinal] = (index, paragraph.offsets.offset(forSourceOffset: target.offset))
            }
            var body = paragraph.paragraph
            body.scannedHeading = finished.startsHeading
            body.printedLink = printedLinks[finished.firstOrdinal]
            result.paragraphs.append(body)
            result.firstLines.append(finished.firstOrdinal)
        }

        // Footnotes held until the paragraph open above them ends (it may run on over the
        // page break): read after it, not in the middle of its sentence.
        var heldNotes: [(placed: Placed, ordinal: Int)] = []

        func feed(_ placed: Placed, ordinal: Int, indentExempt: Bool) {
            if let current = draft {
                let forced = placed.line.tableRow == true || current.last.line.tableRow == true || breaksBefore.contains(ordinal) || current.isLong || placed.startsHeading
                    || (current.startsHeading && !Self.continuesPrintedLine(current.last, with: placed))
                if forced || breaks(between: current.last, and: placed, indentExempt: indentExempt, list: current.list) {
                    finishReleasingNotes()
                }
            }
            if draft == nil {
                draft = Draft(first: placed, ordinal: ordinal)
            } else {
                draft?.join(placed, dehyphenator: dehyphenator)
            }
            if targets.contains(ordinal) { draft?.markTarget(ordinal) }
        }

        func finishReleasingNotes() {
            finish()
            guard !heldNotes.isEmpty else { return }
            let notes = heldNotes
            heldNotes = []
            for note in notes { feed(note.placed, ordinal: note.ordinal, indentExempt: false) }
            finish()
        }

        for (pageIndex, page) in pages.enumerated() {
            try Task.checkCancellation()
            let layout = pageIndex < layouts.count ? layouts[pageIndex] : PageLayout(columns: [], lineGap: 0, pitch: 12)
            let notesStart = page.recognized ? scannedURLNote(in: page) : footnotesStart(in: page.lines, layout: layout)
            var dropCapBottom: Double?
            for (index, line) in page.lines.enumerated() {
                defer { ordinal += 1 }
                var placed = place(line, page: pageIndex, layout: layout, recognized: page.recognized)
                if page.recognized, index == 0 || !Self.sameRow(page.lines[index - 1].box, line.box) {
                    placed.startsHeading = recognizedHeading(at: index, in: page, layout: layout)
                }
                if printedLinks[ordinal] != nil { placed.startsHeading = true }
                if let notesStart, index >= notesStart {
                    heldNotes.append((placed, ordinal))
                    continue
                }
                // Lines beside a drop cap are set in by it; the first line below it ends that.
                let exempt = dropCapBottom.map { line.box.maxY > $0 } ?? false
                if !exempt { dropCapBottom = nil }
                feed(placed, ordinal: ordinal, indentExempt: exempt)
                if let cap = line.dropCap { dropCapBottom = cap.minY }
            }
        }
        finishReleasingNotes()
        if !pendingTargets.isEmpty {
            // Targets after the last text point at its end.
            let index = max(result.paragraphs.count - 1, 0)
            let offset = result.paragraphs.last?.length ?? 0
            for ordinal in pendingTargets { result.targets[ordinal] = (index, offset) }
        }
        return result
    }

    // MARK: Classifying lines

    /// OCR font sizes are normalized. Use the original geometry and a
    /// URL at the bottom of the scan to defer a small, isolated citation.
    private func scannedURLNote(in page: PDFPageText) -> Int? {
        guard let last = page.lines.last, page.lines.count >= 2,
              last.box.maxY < page.height * PageFurniture.bandShare else { return nil }
        var start = page.lines.count - 1
        while start > 0, Self.sameRow(page.lines[start - 1].box, page.lines[start].box) { start -= 1 }
        guard start > 0 else { return nil }
        let above = page.lines[start - 1].box
        guard last.box.height < above.height * PageFurniture.smallSizeRatio,
              above.minY - last.box.maxY > last.box.height * 0.5 else { return nil }
        let label = page.lines[start...].map(\.text).joined().lowercased().filter { !$0.isWhitespace }
        return label.range(of: #"^[•*†‡①-⑳0-9]*https?://"#, options: .regularExpression) == nil ? nil : start
    }

    /// Where a page's footnotes start: the index of the first of its last lines in reading
    /// order that are smaller than the body, sit below all the rest with a gap between, and
    /// open with a note's mark (a number, often raised, or "*", "†"); nil when there are
    /// none, or nothing in the body's size above them.
    func footnotesStart(in lines: [PDFTextLine], layout: PageLayout) -> Int? {
        guard profile.size > 0 else { return nil }
        var start = lines.count
        while start > 0, lines[start - 1].size > 0, lines[start - 1].size < profile.size * PageFurniture.smallSizeRatio {
            start -= 1
        }
        guard start > 0, start < lines.count, Self.opensWithNoteMark(lines[start]) else { return nil }
        let text = lines[..<start]
        guard text.contains(where: { abs($0.size - profile.size) <= profile.size * PageLayout.bodySizeTolerance }),
              let notesTop = lines[start...].map(\.box.maxY).max(), let textBottom = text.map(\.box.minY).min()
        else { return nil }
        return textBottom - notesTop > layout.lineGap + layout.pitch * Self.paragraphGapShare + Self.gapTolerance ? start : nil
    }

    static func opensWithNoteMark(_ line: PDFTextLine) -> Bool {
        if line.spans.first?.style.shift == .superscript { return true }
        guard let first = line.text.first else { return false }
        if "*†‡§¶".contains(first) { return true }
        return (1...3).contains(line.text.prefix { $0.isASCII && $0.isNumber }.count)
    }

    /// Vision can split a heading into several observations. Match the full printed
    /// row before paragraph wrapping can absorb it into the surrounding prose.
    private func recognizedHeading(at index: Int, in page: PDFPageText, layout: PageLayout) -> Bool {
        let lines = page.lines
        var end = index + 1
        while end < lines.count, Self.sameRow(lines[end - 1].box, lines[end].box) { end += 1 }
        if end == index + 1 {
            let text = TextNormalizer.normalize(lines[index].text)
            return HeadingChapters.standard.kind(of: text) != nil || ScanHeadings.path(text) != nil
            || PrintedContents.isCaption(text)
        }
        var row = Draft(first: place(lines[index], page: page.index, layout: layout, recognized: true), ordinal: index)
        for line in lines[(index + 1)..<end] {
            row.join(place(line, page: page.index, layout: layout, recognized: true), dehyphenator: dehyphenator)
        }
        guard let paragraph = row.paragraph(profile: profile)?.paragraph else { return false }
        return HeadingChapters.standard.kind(of: paragraph.text) != nil || ScanHeadings.path(paragraph.text) != nil
            || PrintedContents.isCaption(paragraph.text)
    }

    func place(_ line: PDFTextLine, page: Int, layout: PageLayout, recognized: Bool = false) -> Placed {
        let em = line.size > 0 ? line.size : (profile.size > 0 ? profile.size : 10)
        let column = layout.column(of: line.box, em: em)
        return Placed(
            line: line, page: page, column: column, layout: layout, kind: recognized ? .body : kind(of: line),
            alignment: alignment(of: line.box, in: column, em: em), em: em, recognized: recognized)
    }

    func kind(of line: PDFTextLine) -> Kind {
        guard profile.size > 0, line.size > 0 else { return .body }
        let scalars = line.text.unicodeScalars
        let letters = scalars.filter(\.properties.isAlphabetic).count
        let digits = scalars.filter { $0.properties.numericType != nil }.count
        if line.size >= profile.size * Self.dropCapRatio, line.text.count == 1, letters == 1, digits == 0 {
            return .dropCap
        }
        if line.size >= profile.size * Self.headingRatio, line.text.utf16.count <= Self.maxHeadingLength,
           letters + digits >= 1, line.text.count >= 2 || digits >= 1 {
            return .heading(BodyProfile.sizeKey(line.size))
        }
        return .body
    }

    func alignment(of box: PDFBox, in column: PageLayout.Column, em: Double) -> Alignment {
        let insetLeft = box.minX - column.left
        let insetRight = column.right - box.maxX
        if insetLeft >= 2 * em, insetRight >= 2 * em, abs(insetLeft - insetRight) <= max(Self.edgeTolerance, 0.25 * em) {
            return .center
        }
        if insetLeft >= column.width * 0.3, abs(insetRight) <= 0.5 * em {
            return .trailing
        }
        return .none
    }

    // MARK: Paragraph breaks

    /// The open paragraph is a list item. Distances from the column's left edge, so an item
    /// running on to a page with other margins still lines up.
    struct ListItem: Equatable {
        /// Where the line with the marker starts.
        var markerInset: Double
        /// Where the item's text starts after the marker, as far as is known.
        var textInset: Double?
    }

    func breaks(between previous: Placed, and next: Placed, indentExempt: Bool = false, list: ListItem? = nil) -> Bool {
        if previous.kind == .dropCap { return false }
        let samePage = previous.page == next.page
        let a = previous.line.box
        let b = next.line.box
        let below = samePage && b.midY < a.minY

        if case .heading(let size) = previous.kind {
            // A heading set on two lines.
            guard next.kind == .heading(size), below, previous.alignment == next.alignment,
                  a.minY - b.maxY <= max(a.height, b.height) * 0.8
            else { return true }
            // Left-aligned large text may be paragraphs set large (an introduction): an indent
            // starts the next one, as no heading's second line is indented.
            let indent = b.minX - next.column.left
            return previous.alignment == .none && indent >= max(2, 0.6 * next.em) && abs(a.minX - b.minX) > Self.edgeTolerance
        }
        if case .heading = next.kind { return true }

        if Self.continuesPrintedLine(previous, with: next) { return false }

        let gap = a.minY - b.maxY
        let gapBreaks = below && gap > next.layout.lineGap + next.layout.pitch * Self.paragraphGapShare + Self.gapTolerance
        let indent = b.minX - next.column.left

        // Lists: a marker opens an item; lines set in to where the item's text starts
        // continue it.
        if next.kind == .body, let marker = ListMarker.find(in: next.line.text),
           marker.isBullet || list != nil || previous.line.text.last == ":" {
            return true
        }
        if let list, let textInset = list.textInset, next.kind == .body, samePage ? below : true, !gapBreaks,
           indent > list.markerInset + Self.edgeTolerance, abs(indent - textInset) <= 1.5 * next.em {
            return endsShort(previous, before: next, right: previous.column.right)
        }

        // Full lines set in from both sides by the same amount are a set-off block (a
        // quotation), not centered lines; so are its last line, at its left edge and ending
        // short, and its first line, indented further and ending at its right edge.
        if below, !gapBreaks, previous.kind == .body, next.kind == .body {
            let sameLeft = abs(a.minX - b.minX) <= Self.edgeTolerance
            let sameRight = abs(a.maxX - b.maxX) <= Self.edgeTolerance
            switch (previous.alignment, next.alignment) {
            case (.center, .center) where sameLeft && sameRight: return false
            case (.center, .none) where sameLeft && b.maxX < a.maxX: return false
            case (.none, .center) where sameRight && a.minX > b.minX + Self.edgeTolerance && a.minX - b.minX <= next.column.width * 0.4:
                return false
            default: break
            }
        }
        if previous.alignment != .none || next.alignment != .none { return true }
        if gapBreaks { return true }

        let indented = !indentExempt && indent >= max(2, 0.6 * next.em) && indent <= next.column.width * 0.4
        if indented, abs(a.minX - b.minX) <= Self.edgeTolerance, previous.column == next.column {
            // Equally indented lines are a set-off block (a quotation) as long as each runs to
            // the block's right edge, taken as the column's brought in as far as the left;
            // one that ends short ended its paragraph (lines of dialogue, each indented).
            return endsShort(previous, before: next, right: next.column.right - indent)
        }
        if indented { return true }
        return endsShort(previous, before: next, right: previous.column.right)
    }

    /// The same printed line, cut in two by a wide space (PDFKit hands such a line over in
    /// pieces).
    static func continuesPrintedLine(_ previous: Placed, with next: Placed) -> Bool {
        previous.page == next.page && sameRow(previous.line.box, next.line.box)
    }

    static func sameRow(_ a: PDFBox, _ b: PDFBox) -> Bool {
        let overlap = min(a.maxY, b.maxY) - max(a.minY, b.minY)
        // Adjacent Vision boxes can overlap slightly at the end of a section number.
        let height = min(a.height, b.height)
        return overlap >= height * 0.5 && b.minX >= a.maxX - max(1, height * 0.2)
    }

    /// The line ends further from the right edge than the next line's first word needed:
    /// it ended a paragraph. A line ending in a hyphen continues by definition.
    func endsShort(_ previous: Placed, before next: Placed, right: Double) -> Bool {
        if let last = previous.line.text.last, Dehyphenator.isHyphen(last) || last == "\u{00AD}" { return false }
        let space = right - previous.line.box.maxX
        let em = previous.em
        let needed = firstWordWidth(of: next) + 0.8 * em
        return space > max(needed, em)
    }

    func firstWordWidth(of placed: Placed) -> Double {
        let text = placed.line.text
        guard let first = text.unicodeScalars.first else { return 0 }
        if CJK.isWide(first) { return placed.em }
        let units = max(text.utf16.count, 1)
        let average = placed.line.box.width / Double(units)
        let word = text.prefix { !$0.isWhitespace }
        return Double(word.utf16.count) * average
    }
}

/// A paragraph being joined.
private struct Draft {
    private var text = ""
    private(set) var length = 0
    private var spans: [(range: Range<Int>, style: PDFTextStyle, isDropCap: Bool)] = []
    private(set) var last: Reflow.Placed
    let firstOrdinal: Int
    let startsHeading: Bool
    private let kind: Reflow.Kind
    private var alignment: Reflow.Alignment
    private(set) var targets: [(ordinal: Int, offset: Int)] = []
    /// Set when the paragraph opens with a list marker.
    private(set) var list: Reflow.ListItem?
    /// The marker is a piece of its line alone: the item's text starts with the next piece.
    private var markerAlone = false
    /// Printed lines so far (the pieces of one count once), and whether every one is set in
    /// from its column as a set-off block's lines are: the first by any amount, the rest
    /// at one left edge.
    private var printedLines = 0
    private let firstLeft: Double
    private var blockLeft: Double?
    private var isSetOff = true

    init(first: Reflow.Placed, ordinal: Int) {
        last = first
        firstOrdinal = ordinal
        startsHeading = first.startsHeading
        kind = first.kind
        alignment = first.alignment
        firstLeft = first.line.box.minX
        let text = first.line.text
        if first.kind == .body, let marker = ListMarker.find(in: text) {
            let box = first.line.box
            let markerInset = box.minX - first.column.left
            if marker.length >= text.count {
                markerAlone = true
                list = Reflow.ListItem(markerInset: markerInset, textInset: nil)
            } else {
                let share = Double(text.prefix(marker.length).utf16.count) / Double(max(text.utf16.count, 1))
                list = Reflow.ListItem(markerInset: markerInset, textInset: markerInset + box.width * share)
            }
        }
        notePrintedLine(first, continuesLine: false)
        append(first)
    }

    var isLong: Bool {
        if length >= Reflow.longParagraph * 2 { return true }
        guard length >= Reflow.longParagraph, let end = text.last else { return false }
        return ".!?。！？…\"”’」』".contains(end)
    }

    mutating func markTarget(_ ordinal: Int) {
        // The line just appended starts where its text starts.
        targets.append((ordinal, lastLineStart))
    }

    private var lastLineStart = 0

    mutating func join(_ next: Reflow.Placed, dehyphenator: Dehyphenator) {
        if last.kind != .dropCap {
            text.append(separator(before: next.line.text, dehyphenator: dehyphenator))
            length = text.utf16.count
        }
        // Centered body lines join only as a set-off block, which is not centered text.
        if next.alignment != alignment || (next.alignment == .center && next.kind == .body) { alignment = .none }
        let continuesLine = Reflow.continuesPrintedLine(last, with: next)
        if markerAlone {
            markerAlone = false
            if continuesLine { list?.textInset = next.line.box.minX - next.column.left }
        }
        notePrintedLine(next, continuesLine: continuesLine)
        last = next
        append(next)
    }

    private mutating func notePrintedLine(_ placed: Reflow.Placed, continuesLine: Bool) {
        guard !continuesLine else { return }
        printedLines += 1
        guard isSetOff else { return }
        let left = placed.line.box.minX
        let inset = left - placed.column.left
        guard placed.kind == .body, inset >= max(2, 0.6 * placed.em), inset <= placed.column.width * 0.4 else {
            isSetOff = false
            return
        }
        guard printedLines > 1 else { return }
        if let blockLeft {
            if abs(left - blockLeft) > Reflow.edgeTolerance { isSetOff = false }
        } else {
            blockLeft = left
            // The first line may be indented further than the rest, never less.
            if firstLeft < left - Reflow.edgeTolerance { isSetOff = false }
        }
    }

    private mutating func append(_ placed: Reflow.Placed) {
        lastLineStart = length
        if placed.recognized {
            // Use OCR geometry for wrapping only. Preserve real inline styles from
            // any native text on the other side of a page break.
            alignment = .none
            isSetOff = false
        } else {
            let isCap = placed.kind == .dropCap || placed.line.dropCap != nil
            for (index, span) in placed.line.spans.enumerated() {
                spans.append((
                    range: length + span.range.lowerBound..<length + span.range.upperBound, style: span.style,
                    isDropCap: isCap && index == 0))
            }
        }
        text.append(placed.line.text)
        length += placed.line.text.utf16.count
    }

    /// What goes between the text so far and the next line; may take out a hyphen that
    /// split a word.
    private mutating func separator(before next: String, dehyphenator: Dehyphenator) -> String {
        guard let end = text.last, let start = next.first else { return "" }
        if end == "\u{00AD}" {
            removeLast()
            return ""
        }
        if Dehyphenator.isHyphen(end), let before = text.dropLast().last, !before.isWhitespace {
            let head = text.dropLast()
            let firstPart = String(head.reversed().prefix(while: Dehyphenator.isWordLetter).reversed())
            let secondPart = String(next.prefix(while: Dehyphenator.isWordLetter))
            if !firstPart.isEmpty, !secondPart.isEmpty {
                if start.isUppercase { return "" }
                if dehyphenator.joins(firstPart, secondPart) { removeLast() }
                return ""
            }
            // Digits on either side ("mid-1990s", "1990-1995", "COVID-19"): the hyphen stays.
            if start.isLetter || start.isNumber { return "" }
        }
        if end == "—" || end == "–" || end == "/" {
            return text.dropLast().last == " " ? " " : ""
        }
        if CJK.nearestIsWide(in: text.unicodeScalars.reversed()) || CJK.nearestIsWide(in: next.unicodeScalars) {
            return ""
        }
        return " "
    }

    private mutating func removeLast() {
        text.removeLast()
        length = text.utf16.count
        spans = spans.compactMap { span in
            let upper = min(span.range.upperBound, length)
            return span.range.lowerBound < upper ? (span.range.lowerBound..<upper, span.style, span.isDropCap) : nil
        }
    }

    /// The finished paragraph and the map from offsets in the joined text to the normalized
    /// one; nil when nothing is left once normalized.
    func paragraph(profile: BodyProfile) -> (paragraph: PDFParagraph, offsets: NormalizedText)? {
        let normalized = TextNormalizer.normalizeWithOffsets(text)
        guard !normalized.text.isEmpty else { return nil }
        var headingSize: Double?
        if case .heading(let size) = kind, length <= Reflow.maxHeadingLength { headingSize = size }

        var byKind: [ChapterContent.StyleRun.Kind: [Range<Int>]] = [:]
        var order: [ChapterContent.StyleRun.Kind] = []
        for span in spans {
            for kind in Self.kinds(of: span.style, profile: profile, isHeading: headingSize != nil, isDropCap: span.isDropCap) {
                if byKind[kind] == nil { order.append(kind) }
                byKind[kind, default: []].append(span.range)
            }
        }
        var runs: [ChapterContent.StyleRun] = []
        for kind in order {
            // Neighboring spans (a font change, the space where two lines joined) make one run.
            var merged: [Range<Int>] = []
            for range in byKind[kind] ?? [] {
                if let previous = merged.last, range.lowerBound <= previous.upperBound + 1 {
                    merged[merged.count - 1] = previous.lowerBound..<max(previous.upperBound, range.upperBound)
                } else {
                    merged.append(range)
                }
            }
            runs += merged.map { ChapterContent.StyleRun(range: normalized.range(forSourceRange: $0), kind: kind) }
        }
        let textLength = normalized.text.utf16.count
        switch alignment {
        case .center: runs.append(.init(range: 0..<textLength, kind: .alignment(.center)))
        case .trailing: runs.append(.init(range: 0..<textLength, kind: .alignment(.trailing)))
        case .none: break
        }
        // Lines set in from the column as one block: a quotation, a letter (decision 70).
        if isSetOff, printedLines >= 2, list == nil, headingSize == nil {
            runs.append(.init(range: 0..<textLength, kind: .block(.quote, accent: nil)))
        }
        let paragraph = PDFParagraph(
            text: normalized.text, runs: ChapterContent.StyleRun.stored(runs, in: normalized.text),
            headingSize: headingSize, length: textLength)
        return (paragraph, normalized)
    }

    /// The inline runs a span's style asks for, against the body (decision 70): bold and
    /// italic where the body is not, colors other than the body's (no grays), raised and
    /// lowered text, and other sizes except in headings and on a drop cap.
    static func kinds(of style: PDFTextStyle, profile: BodyProfile, isHeading: Bool, isDropCap: Bool) -> [ChapterContent.StyleRun.Kind] {
        var kinds: [ChapterContent.StyleRun.Kind] = []
        if style.isBold, !profile.isBold, !isHeading { kinds.append(.strong) }
        if style.isItalic, !profile.isItalic { kinds.append(.emphasis) }
        if let color = profile.distinctColor(style.color) { kinds.append(.color(color)) }
        switch style.shift {
        case .superscript: kinds.append(.superscript)
        case .subscript: kinds.append(.subscript)
        case .none:
            guard !isHeading, !isDropCap, profile.size > 0, style.size > 0 else { break }
            let ratio = style.size / profile.size
            guard abs(ratio - 1) > ChapterContent.StyleRun.textScaleTolerance else { break }
            let range = ChapterContent.StyleRun.textScaleRange
            let clamped = min(max(ratio, range.lowerBound), range.upperBound)
            kinds.append(.textScale((clamped * 100).rounded() / 100))
        }
        return kinds
    }
}

/// A list item's marker at the start of a line: a bullet ("•"), or a number, a letter or a
/// roman numeral closed by a period or a parenthesis ("2.", "b)", "(iv)").
enum ListMarker {
    static let bullets: Set<Character> = [
        "•", "◦", "▪", "▫", "●", "○", "■", "□", "◆", "◇", "►", "▸", "‣", "⁃", "➢", "➤", "✓", "✔", "❖",
    ]

    struct Found: Equatable {
        /// Characters from the line's start to its text: the marker and the spaces after it.
        var length: Int
        var isBullet: Bool
    }

    /// The marker opening `text`, followed by a space or nothing else.
    static func find(in text: String) -> Found? {
        guard let first = text.first else { return nil }
        if bullets.contains(first) {
            let rest = text.dropFirst()
            guard rest.first.map(\.isWhitespace) ?? true else { return nil }
            return Found(length: 1 + rest.prefix(while: \.isWhitespace).count, isBullet: true)
        }
        var rest = Substring(text)
        let opened = rest.first == "("
        if opened { rest = rest.dropFirst() }
        let token = rest.prefix { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let isNumber = (1...3).contains(token.count) && token.allSatisfy(\.isNumber)
        let isLetter = token.count == 1 && token.allSatisfy(\.isLetter)
        guard isNumber || isLetter || PageNumberPattern.isRomanNumeral(token) else { return nil }
        rest = rest.dropFirst(token.count)
        guard let close = rest.first, opened ? close == ")" : (close == "." || close == ")") else { return nil }
        rest = rest.dropFirst()
        guard rest.first.map(\.isWhitespace) ?? true else { return nil }
        let spaces = rest.prefix(while: \.isWhitespace).count
        return Found(length: text.count - rest.count + spaces, isBullet: false)
    }
}

/// Characters written without spaces between them: Han, kana, CJK punctuation and
/// full-width forms. Hangul is not among them: Korean puts spaces between words.
enum CJK {
    static func isWide(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x2E80...0x2FDF, 0x3000...0x303F, 0x3040...0x30FF, 0x3100...0x312F, 0x31A0...0x31FF,
             0x3200...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFE10...0xFE1F,
             0xFE30...0xFE4F, 0xFF00...0xFFEF, 0x20000...0x3FFFF:
            return true
        default:
            return false
        }
    }

    /// The first letter, digit or wide character within a few characters is wide: quotes
    /// and other punctuation between a line's end and a Chinese word do not ask for a space.
    static func nearestIsWide<S: Sequence<Unicode.Scalar>>(in scalars: S) -> Bool {
        for scalar in scalars.prefix(4) {
            if isWide(scalar) { return true }
            if scalar.properties.isAlphabetic || scalar.properties.numericType != nil { return false }
        }
        return false
    }
}
