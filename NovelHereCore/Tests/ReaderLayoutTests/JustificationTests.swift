import CoreModel
import CoreText
import Foundation
import Testing
@testable import ReaderLayout

/// Justified Chinese lines (`PageFrame.maximumJustification`): a line that cannot take what
/// follows it (a run of digits, which never breaks) is left ragged instead of letter-spaced
/// across the column; other lines stay flush.
struct JustificationTests {
    static let appearance = ReaderAppearance(indentsFirstLine: false, justifies: true)

    static func frame(_ paragraph: String) -> (PageFrame, ChapterText) {
        let content = ChapterContent(title: "", text: paragraph)
        let text = ChapterText(content: content, appearance: appearance, palette: Fixture.palette, language: "zh-CN")
        return (PageFrame(text: text, page: Page(range: 0..<text.length), spec: Fixture.phone), text)
    }

    /// Each line but the paragraph's last is flush with the column, or short of it by more
    /// than justification may add.
    static func expectFlushOrRagged(_ frame: PageFrame, _ text: ChapterText, sourceLocation: SourceLocation = #_sourceLocation) {
        let column = Fixture.phone.textRect
        let em = CTFontGetSize(text.style.body)
        for (index, line) in frame.lines.enumerated().dropLast() {
            let shortfall = column.maxX - line.rect.maxX
            let gaps = CGFloat(max(line.range.count - 1, 1))
            #expect(shortfall < 0.5 || shortfall > gaps * em * PageFrame.maximumJustification - 0.5,
                    "line \(index) is short by \(shortfall)", sourceLocation: sourceLocation)
        }
    }

    /// Sixteen characters, then sixteen digits that cannot share their line: CoreText
    /// spreads the sixteen characters over the whole column (seen as wide gaps between
    /// every character); the first line keeps its natural spacing now.
    @Test func aLineBeforeAnUnbreakableRunIsLeftRagged() {
        let paragraph = String(repeating: "天", count: 16) + "1999032019990320" + String(repeating: "地", count: 40)
        let (frame, text) = Self.frame(paragraph)
        let column = Fixture.phone.textRect
        let first = frame.lines[0]
        #expect(first.range == 0..<16)
        let natural = CGFloat(16) * CTFontGetSize(text.style.body)
        #expect(abs(first.rect.width - natural) < 1, "\(first.rect.width) for \(natural)")
        #expect(column.maxX - first.rect.maxX > 2 * CTFontGetSize(text.style.body))
        Self.expectFlushOrRagged(frame, text)
        // The lines after it are flush.
        #expect(frame.lines.dropFirst().dropLast().allSatisfy { abs(column.maxX - $0.rect.maxX) < 0.5 })
    }

    /// Ordinary Chinese prose stays justified: every line flush or, rarely, ragged by more
    /// than the cap.
    @Test func proseStaysJustified() {
        for passage in Fixture.passages.prefix(12) {
            let (frame, text) = Self.frame(passage)
            Self.expectFlushOrRagged(frame, text)
        }
    }

    /// Highlights, hit-testing and drawing follow the ragged line's own glyphs.
    @Test func aRaggedLinesHighlightEndsWithItsText() {
        let paragraph = String(repeating: "天", count: 16) + "1999032019990320" + String(repeating: "地", count: 40)
        let (frame, _) = Self.frame(paragraph)
        let rect = frame.highlightRects(for: 0..<16)
        #expect(rect.count == 1)
        #expect(abs((rect.first?.maxX ?? 0) - frame.lines[0].rect.maxX) < 0.5)
        #expect(frame.offset(at: CGPoint(x: frame.lines[0].rect.maxX - 2, y: frame.lines[0].rect.midY)) == 15)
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
