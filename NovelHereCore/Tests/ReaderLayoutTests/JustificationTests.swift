import CoreModel
import CoreText
import Foundation
import Testing
@testable import ReaderLayout

/// Justified lines (`LineJustification`): a line's room is shared by its word spaces and the
/// gaps beside CJK characters, never between the letters of a word. A line too loose
/// to justify keeps its natural spacing. The paragraphs are the tutorial books'
/// (decision 123), where bold words and Latin words in Chinese text showed the problem.
struct JustificationTests {
    static let appearance = ReaderAppearance(indentsFirstLine: false, justifies: true)

    /// A one-paragraph chapter of `markup`, whose `<b>` ... `</b>` are strong runs, set as
    /// one page.
    static func frame(
        _ markup: String, language: String = "zh-CN", appearance: ReaderAppearance = appearance
    ) -> (PageFrame, ChapterText) {
        var text = ""
        var runs: [ChapterContent.StyleRun] = []
        var rest = Substring(markup)
        var bold = false
        while !rest.isEmpty {
            let tag = rest.range(of: bold ? "</b>" : "<b>")
            let piece = tag.map { rest[..<$0.lowerBound] } ?? rest
            let start = text.utf16.count
            text += piece
            if bold { runs.append(ChapterContent.StyleRun(range: start..<text.utf16.count, kind: .strong)) }
            rest = tag.map { rest[$0.upperBound...] } ?? ""
            bold.toggle()
        }
        let content = ChapterContent(title: "", text: text, styleRuns: runs)
        let chapter = ChapterText(content: content, appearance: appearance, palette: Fixture.palette, language: language)
        return (PageFrame(text: chapter, page: Page(range: 0..<chapter.length), spec: Fixture.phone), chapter)
    }

    /// Where the line's last glyph ends, in page coordinates (its trailing spaces left out).
    static func visibleEnd(of index: Int, in frame: PageFrame) -> CGFloat {
        frame.textRect.minX + frame.origins[index].x + LineJustification.visibleWidth(of: frame.ctLines[index])
    }

    /// Each line but the paragraph's last ends at the column's edge: its last glyph, and its
    /// rect (the spaces it ends with take no room, as in CoreText's justified lines).
    static func expectFlush(_ frame: PageFrame, sourceLocation: SourceLocation = #_sourceLocation) {
        for index in frame.lines.indices.dropLast() {
            let shortfall = frame.textRect.maxX - visibleEnd(of: index, in: frame)
            #expect(abs(shortfall) < 0.5, "line \(index) is short by \(shortfall)", sourceLocation: sourceLocation)
            let overshoot = frame.lines[index].rect.maxX - frame.textRect.maxX
            #expect(abs(overshoot) < 0.5, "line \(index)'s rect ends \(overshoot) past the column", sourceLocation: sourceLocation)
        }
    }

    /// Where each character's glyph is drawn along the line, by its string index (the
    /// first glyph of those it has). CoreText's caret offsets would not do: it puts the
    /// caret halfway through the room added after a character.
    static func glyphPositions(_ line: CTLine) -> [Int: CGFloat] {
        var positions: [Int: CGFloat] = [:]
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let count = CTRunGetGlyphCount(run)
            var points = [CGPoint](repeating: .zero, count: count)
            var indices = [CFIndex](repeating: 0, count: count)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &points)
            CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
            for (point, index) in zip(points, indices) where positions[index] == nil { positions[index] = point.x }
        }
        return positions
    }

    /// The room justification added between the characters at `offset` and `offset + 1`.
    static func added(after offset: Int, shown: [Int: CGFloat], natural: [Int: CGFloat]) -> CGFloat? {
        guard let first = shown[offset], let second = shown[offset + 1], let set = natural[offset],
              let next = natural[offset + 1]
        else { return nil }
        return (second - first) - (next - set)
    }

    /// No two letters or digits next to each other in a word are further apart than at the
    /// line's natural spacing (the pages here start at the chapter's start, so the frame's
    /// string is the chapter's).
    static func expectNoLetterSpacing(_ frame: PageFrame, _ text: ChapterText, sourceLocation: SourceLocation = #_sourceLocation) {
        let typesetter = CTTypesetterCreateWithAttributedString(text.string)
        let units = text.string.string as NSString
        func isWordCharacter(_ index: Int) -> Bool {
            let scalar = UInt32(units.character(at: index))
            guard !LineJustification.isCJK(scalar), let character = Unicode.Scalar(scalar) else { return false }
            return character.properties.isAlphabetic || character.properties.numericType != nil
        }
        for (index, line) in frame.ctLines.enumerated() {
            let range = CTLineGetStringRange(line)
            let shown = glyphPositions(line)
            let natural = glyphPositions(CTTypesetterCreateLine(typesetter, range))
            for offset in range.location..<(range.location + range.length - 1)
            where isWordCharacter(offset) && isWordCharacter(offset + 1) {
                guard let added = added(after: offset, shown: shown, natural: natural) else { continue }
                #expect(abs(added) < 0.01,
                        "line \(index): \(units.substring(with: NSRange(location: offset, length: 2))) spread by \(added)",
                        sourceLocation: sourceLocation)
            }
        }
    }

    static func line(_ frame: PageFrame, _ text: ChapterText, endingWith ending: String) -> Int? {
        let units = text.string.string as NSString
        return frame.lines.firstIndex { line in
            units.substring(with: NSRange(line.range)).trimmingCharacters(in: .whitespaces).hasSuffix(ending)
        }
    }

    // MARK: - Where the room goes

    @Test func roomGoesToWordSpacesNotTrailingOnes() {
        let line = "the iPhone Settings app, tap " as NSString
        let gaps = LineJustification.gaps(in: line, 0..<line.length)
        #expect(gaps == [3..<4, 10..<11, 19..<20, 24..<25])
    }

    /// Between CJK characters and at a Latin word's ends, never inside the word, after an
    /// opening quotation mark or before a closing one or a full stop.
    @Test func roomGoesBesideCJKCharacters() {
        let line = "如“NovelHere继续”。全部" as NSString
        let gaps = LineJustification.gaps(in: line, 0..<line.length).map { line.substring(with: NSRange($0)) }
        #expect(gaps == ["如", "e", "继", "。", "全"])
    }

    @Test func noRoomInsideEllipsesDigitsOrLeadingSpaces() {
        let ellipsis = "天地……人" as NSString
        #expect(LineJustification.gaps(in: ellipsis, 0..<ellipsis.length).map { ellipsis.substring(with: NSRange($0)) }
            == ["天", "地", "…"])
        let digits = "1999032019990320" as NSString
        #expect(LineJustification.gaps(in: digits, 0..<digits.length).isEmpty)
        let indented = "\u{3000}\u{3000}他说" as NSString
        #expect(LineJustification.gaps(in: indented, 0..<indented.length) == [2..<3])
    }

    // MARK: - The tutorial's paragraphs (the Chinese one as worded before decision 125, kept for its Latin words)

    /// The next bold word would force the preceding four spaces far past 133%.
    @Test func anEnglishLineBeforeABoldWordKeepsItsNaturalSpacing() throws {
        let (frame, text) = Self.frame(
            "No Action button? Use Back Tap: in the iPhone <b>Settings</b> app, tap <b>Accessibility</b>, then "
                + "<b>Touch</b>, then <b>Back Tap</b>. Choose <b>Double Tap</b> or <b>Triple Tap</b>, then scroll down "
                + "to the <b>Shortcuts</b> section and pick yours. Now double-tap or triple-tap the back of your "
                + "iPhone, whichever you chose. You can also add your shortcut to Control Center.",
            language: "en", appearance: ReaderAppearance(justifies: true))
        let index = try #require(Self.line(frame, text, endingWith: "app, tap"))
        let line = frame.ctLines[index]
        let natural = CTTypesetterCreateLine(CTTypesetterCreateWithAttributedString(text.string), CTLineGetStringRange(line))
        #expect(Self.glyphPositions(line) == Self.glyphPositions(natural))
        #expect(Self.visibleEnd(of: index, in: frame) < frame.textRect.maxX - 1)
        Self.expectNoLetterSpacing(frame, text)
    }

    /// Measure the column from this font so the one space on the first line
    /// needs exactly 32% or 34% extra. An untagged chapter uses the same limit.
    @Test(arguments: ["en-US", ""])
    func wordSpacingUsesTheFontsNaturalSpace(language: String) throws {
        let (_, text) = Self.frame("Two words followed by more words.", language: language)
        let typesetter = CTTypesetterCreateWithAttributedString(text.string)
        let natural = CTTypesetterCreateLine(typesetter, CFRange(location: 0, length: 10))
        let positions = Self.glyphPositions(natural)
        let space = try #require(positions[4]) - (try #require(positions[3]))
        for expansion: CGFloat in [0.32, 0.34] {
            var spec = Fixture.phone
            spec.size.width = spec.insets.left + spec.insets.right + LineJustification.visibleWidth(of: natural) + space * expansion
            let frame = PageFrame(text: text, page: Page(range: 0..<text.length), spec: spec)
            #expect(frame.lines[0].range == 0..<10)
            let shown = Self.glyphPositions(frame.ctLines[0])
            let added = try #require(Self.added(after: 3, shown: shown, natural: positions))
            #expect(abs(added - (expansion < 0.33 ? space * expansion : 0)) < 0.01)
            let mark = try #require(frame.highlightRects(for: 0..<9).first)
            #expect(abs(mark.maxX - Self.visibleEnd(of: 0, in: frame)) < 0.5)
            #expect(frame.offset(at: CGPoint(x: mark.maxX - 2, y: mark.midY)) == 8)
            Self.expectNoLetterSpacing(frame, text)
        }
    }

    /// "可以打开“目" ended short: 录”。 could not fit after it, nor ” or 。 begin a line.
    @Test func aChineseLineBeforeABoldWordIsFlush() {
        let (frame, text) = Self.frame(
            "轻点顶部的章节标题可以打开“<b>目录</b>”。用目录顶部的图标，还可以切换到“<b>书签</b>”、“<b>搜索</b>”和“<b>替换</b>”。"
                + "在“替换”中可以修改书里的文字，或者纠正人名、多音字的读音。",
            appearance: ReaderAppearance(justifies: true))
        Self.expectFlush(frame)
        Self.expectNoLetterSpacing(frame, text)
    }

    /// "N o v e l H e r e继续": the letters of a Latin word in Chinese text were spread like
    /// the Han characters around it, and the spaces beside "App" took most of a line's room.
    @Test func aLatinWordInChineseTextKeepsItsLetters() throws {
        let (frame, text) = Self.frame(
            "Siri 无需设置就能控制 NovelHere。说“嘿 Siri，听书继续”，就会从上次停下的地方接着读，App 没打开也可以。"
                + "还可以说“听书暂停”、“听书定时关闭”或“听书读到哪了”。把“听书”换成 NovelHere 也行，比如“NovelHere继续”。"
                + "全部指令可在 NovelHere 的“<b>设置</b>”标签中，轻点“<b>Siri 快捷指令</b>”查看。",
            appearance: ReaderAppearance(justifies: true))
        Self.expectFlush(frame)
        Self.expectNoLetterSpacing(frame, text)
        // The spaces get no more than the gaps between Han characters.
        guard let index = Self.line(frame, text, endingWith: "还可以说") else {
            Issue.record("no line ends with 还可以说")
            return
        }
        let line = frame.ctLines[index]
        let units = text.string.string as NSString
        let range = CTLineGetStringRange(line)
        let shown = Self.glyphPositions(line)
        let natural = Self.glyphPositions(CTTypesetterCreateLine(CTTypesetterCreateWithAttributedString(text.string), range))
        let space = units.range(of: " 没", range: NSRange(location: range.location, length: range.length)).location
        let han = units.range(of: "打开", range: NSRange(location: range.location, length: range.length)).location
        let atSpace = try #require(Self.added(after: space, shown: shown, natural: natural))
        let atHan = try #require(Self.added(after: han, shown: shown, natural: natural))
        #expect(atHan > 0.1)
        #expect(abs(atSpace - atHan) < 0.01, "\(atSpace) at the space, \(atHan) between Han characters")
    }

    // MARK: - Unbreakable runs

    /// Sixteen characters, then sixteen digits that cannot share their line: the sixteen
    /// characters share the room, and the digits keep their spacing.
    @Test func aLineBeforeAnUnbreakableRunIsFlush() {
        let paragraph = String(repeating: "天", count: 16) + "1999032019990320" + String(repeating: "地", count: 40)
        let (frame, text) = Self.frame(paragraph)
        #expect(frame.lines[0].range == 0..<16)
        Self.expectFlush(frame)
        Self.expectNoLetterSpacing(frame, text)
    }

    /// Two characters before a run of digits that fills most of a line would be spread
    /// across the column: the line keeps its natural spacing.
    @Test func aLineThatWouldScatterKeepsItsNaturalSpacing() {
        let paragraph = "天地" + String(repeating: "1234567890", count: 3) + String(repeating: "地", count: 40)
        let (frame, text) = Self.frame(paragraph)
        let column = Fixture.phone.textRect
        let em = CTFontGetSize(text.style.body)
        let first = frame.lines[0]
        #expect(first.range == 0..<2)
        #expect(abs(first.rect.width - 2 * em) < 1, "\(first.rect.width) for \(2 * em)")
        #expect(column.maxX - first.rect.maxX > 10 * em)
        Self.expectNoLetterSpacing(frame, text)
        #expect(frame.lines.dropFirst().dropLast().allSatisfy { abs(column.maxX - $0.rect.maxX) < 0.5 })
    }

    /// Highlights, hit-testing and drawing follow the ragged line's own glyphs.
    @Test func aRaggedLinesHighlightEndsWithItsText() {
        let paragraph = "天地" + String(repeating: "1234567890", count: 3) + String(repeating: "地", count: 40)
        let (frame, _) = Self.frame(paragraph)
        let rect = frame.highlightRects(for: 0..<2)
        #expect(rect.count == 1)
        #expect(abs((rect.first?.maxX ?? 0) - frame.lines[0].rect.maxX) < 0.5)
        #expect(frame.offset(at: CGPoint(x: frame.lines[0].rect.maxX - 2, y: frame.lines[0].rect.midY)) == 1)
    }

    /// A loose line's highlight ends at the last visible glyph.
    @Test func aHighlightFollowsTheNaturalGlyphs() {
        let (frame, text) = Self.frame(
            "NovelHere reads your own e-books aloud, sentence by sentence, and highlights each sentence as it’s "
                + "read. It opens DRM-free books in EPUB, TXT, PDF, MOBI, AZW3 and other formats.",
            language: "en", appearance: ReaderAppearance(justifies: true))
        guard let index = Self.line(frame, text, endingWith: "sentence, and") else {
            Issue.record("no line ends with sentence, and")
            return
        }
        Self.expectNoLetterSpacing(frame, text)
        let line = frame.lines[index]
        let rects = frame.highlightRects(for: line.range.lowerBound..<(line.range.upperBound - 1))
        #expect(rects.count == 1)
        #expect(abs((rects.first?.maxX ?? 0) - Self.visibleEnd(of: index, in: frame)) < 0.5)
    }

    /// Ordinary Chinese prose stays justified: every line flush.
    @Test func proseStaysJustified() {
        for passage in Fixture.passages.prefix(12) {
            let (frame, text) = Self.frame(passage)
            Self.expectFlush(frame)
            Self.expectNoLetterSpacing(frame, text)
        }
    }

    /// A right-to-left line left at its natural spacing stays against the right edge, where
    /// its paragraph begins, rather than where the justified line's origin was (the left).
    @Test func aRaggedRightToLeftLineStaysOnTheRight() {
        let long = String(repeating: "\u{05D0}\u{05D1}\u{05D2}", count: 14)
        let paragraph = "\u{05E9}\u{05DC}\u{05D5}\u{05DD} \u{05E2}\u{05D5}\u{05DC}\u{05DD} \u{05D8}\u{05D5}\u{05D1} " + long
            + String(repeating: " \u{05E9}\u{05DC}\u{05D5}\u{05DD}", count: 30)
        let content = ChapterContent(title: "", text: paragraph)
        let text = ChapterText(content: content, appearance: Self.appearance, palette: Fixture.palette, language: "he")
        #expect(text.style.isRightToLeft)
        let frame = PageFrame(text: text, page: Page(range: 0..<text.length), spec: Fixture.phone)
        let column = Fixture.phone.textRect
        let em = CTFontGetSize(text.style.body)
        let first = frame.lines[0]
        // Left ragged: short of the column by more than justification may add...
        #expect(first.rect.minX - column.minX > 2 * em, "first line spans \(first.rect.minX)...\(first.rect.maxX)")
        // ...and flush with its right edge.
        #expect(abs(column.maxX - first.rect.maxX) < 1, "first line ends at \(first.rect.maxX), column at \(column.maxX)")
    }
}
