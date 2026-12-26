import BookLibrary
import CoreGraphics
import CoreModel
import CoreText
import Foundation
import ReaderLayout
import Testing
@testable import NovelHere

/// The book's own formatting in the reader's style (decision 70): the Book Formatting switch
/// sets the text anew and lays it out again, as it moves characters; Increase Contrast
/// fits the book's colors to 7:1 and only colors, so the pages stay.
struct ReaderBookFormattingTests {
    private func style(
        _ appearance: ReaderAppearance = ReaderAppearance(), palette: ReaderPalette = ReaderTheme.paper.palette,
        increasedContrast: Bool = false
    ) -> ReaderTextStyle {
        ReaderTextStyle(
            appearance: appearance, palette: palette, language: "zh-Hans", displayScale: 3,
            longerSide: 874, font: .system, boldText: false, increasedContrast: increasedContrast)
    }

    @Test func theBookFormattingSwitchLaysOutAgain() {
        var off = ReaderAppearance()
        off.showsBookFormatting = false
        #expect(style(off) != style())
        #expect(!style(off).laysOutLike(style()))
        // The page turn and keeping the screen on still leave it alone.
        var turned = off
        turned.pageTurn = .curl
        turned.keepsScreenOn = true
        #expect(style(turned) == style(off))
    }

    @Test func increaseContrastRecolorsWithoutLayingOutAgain() {
        let increased = style(increasedContrast: true)
        #expect(increased != style())
        #expect(increased.laysOutLike(style()))
        #expect(style().laysOutLike(increased))
    }

    /// What the loader sets a chapter with (`ChapterTextLoader.text`): the style's Increase
    /// Contrast reaches the book's colors: on Paper the page's 7:1 asks more than its 4.5:1,
    /// so the two differ.
    @Test func theStylesContrastReachesTheBooksColors() {
        let content = ChapterContent(
            title: "One", text: "红色的字",
            styleRuns: [ChapterContent.StyleRun(range: 0..<2, kind: .color(ReaderColor(hex: 0xFF0000)))])
        let palette = ReaderTheme.paper.palette
        var drawn: [[Double]] = []
        for increasedContrast in [false, true] {
            let text = ChapterTextLoader.text(
                of: content, pictureSizes: [:], style: style(palette: palette, increasedContrast: increasedContrast))
            let value = text.string.attribute(.init(kCTForegroundColorAttributeName as String), at: 0, effectiveRange: nil)
            let components = (value as! CGColor).components ?? []
            let expected = palette.fittedBookColor(ReaderColor(hex: 0xFF0000), increasedContrast: increasedContrast)
            #expect(components.count >= 3)
            #expect(components.prefix(3).map(Double.init) == [expected.red, expected.green, expected.blue])
            drawn.append(components.prefix(3).map(Double.init))
        }
        #expect(drawn[0] != drawn[1])
    }
}

extension ReaderBookFormattingTests {
    @Test func formattingIsLocalWhileOtherAppearanceChangesRemainShared() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var global = ReaderAppearance()
        global.showsBookFormatting = false
        var first = BookFormattingPreference(bookID: "one", defaults: defaults)
        var edited = first.applying(to: global)
        #expect(!edited.showsBookFormatting)
        edited.showsBookFormatting = true
        #expect(first.update(edited, global: global) == global)
        edited.justifies.toggle()
        let shared = first.update(edited, global: global)
        #expect(shared.justifies == edited.justifies)
        #expect(!shared.showsBookFormatting)
        let reopened = BookFormattingPreference(bookID: "one", defaults: defaults)
        let other = BookFormattingPreference(bookID: "two", defaults: defaults)
        #expect(reopened.applying(to: shared) == edited)
        #expect(other.applying(to: shared) == shared)
    }

    @Test func pdfContentsChoiceIsPerBookAndSurvivesReopening() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = PDFContentsPreference.key("one")
        #expect(!defaults.bool(forKey: key))
        defaults.set(true, forKey: key)
        let reopened = try #require(UserDefaults(suiteName: suite))
        #expect(reopened.bool(forKey: key))
        #expect(!reopened.bool(forKey: PDFContentsPreference.key("two")))
        reopened.set(false, forKey: key)
        #expect(!defaults.bool(forKey: key))
    }
}
