import CoreGraphics
import CoreModel
import CoreText
import Foundation
import Testing
@testable import ReaderLayout

/// The book's own formatting in a chapter's string (decision 70): each kind of run sets the
/// attributes the reader draws it with, fitted to the theme and the appearance, and with
/// Book Formatting off the string is what the reader set before it was kept.
@Suite struct BookFormattingStringTests {
    static let chapter = FormattedChapter.everything

    @Test(arguments: [ReaderTheme.paper, .dark])
    func withBookFormattingOffTheStringIsTheStructureAlone(theme: ReaderTheme) {
        let off = Fixture.formatted(Self.chapter.content, shows: false, theme: theme)
        let before = Fixture.formatted(Self.chapter.structureOnly, shows: false, theme: theme)
        #expect(off.string.isEqual(to: before.string))
        #expect(off.blocks.isEmpty)
        #expect(off.layoutKey == before.layoutKey)
        // Formatting shown but none in the book: the same string as well.
        let plain = Fixture.formatted(Self.chapter.structureOnly, shows: true, theme: theme)
        #expect(plain.string.isEqual(to: before.string))
        // A chapter with formatting, shown, is set otherwise.
        let on = Fixture.formatted(Self.chapter.content, shows: true, theme: theme)
        #expect(!on.string.isEqual(to: before.string))
        #expect(on.string.string == before.string.string)
    }

    @Test func colorsAreFittedToThePage() {
        let red = Self.chapter.range("red").lowerBound
        for theme in ReaderTheme.named {
            let palette = theme.palette
            for increasedContrast in [false, true] {
                let text = Fixture.formatted(Self.chapter.content, theme: theme, increasedContrast: increasedContrast)
                let expected = palette.fittedBookColor(ReaderColor(hex: 0xFF0000), increasedContrast: increasedContrast)
                #expect(text.color(at: red) == expected.cgColor, "\(theme)")
                let components = text.color(at: red).components!
                let drawn = ReaderColor(red: components[0], green: components[1], blue: components[2])
                #expect(ReaderPalette.contrast(drawn, palette.background) >= (increasedContrast ? 7 : 4.5))
                // A gray is the theme's text; the body is untouched.
                #expect(text.color(at: Self.chapter.range("gray").lowerBound) == palette.text.cgColor)
                #expect(text.color(at: Self.chapter.range("body").lowerBound) == palette.text.cgColor)
                // A heading keeps its color, fitted, and its size.
                let heading = Self.chapter.range("heading").lowerBound
                #expect(
                    text.color(at: heading)
                        == palette.fittedBookColor(ReaderColor(hex: 0xB50A02), increasedContrast: increasedContrast).cgColor)
            }
        }
    }

    /// Text in a box is fitted against the box's tint, which it is drawn on.
    @Test func colorsInABoxAreFittedToItsTint() {
        for theme in ReaderTheme.named {
            let palette = theme.palette
            let text = Fixture.formatted(Self.chapter.content, theme: theme)
            let expected = palette.fittedBookColor(ReaderColor(hex: 0xC0392B), on: palette.bookBoxTint, increasedContrast: false)
            #expect(text.color(at: Self.chapter.range("boxRed").lowerBound) == expected.cgColor, "\(theme)")
        }
    }

    @Test func sizesAreTheBodysTimesTheScale() {
        let text = Fixture.formatted(Self.chapter.content)
        #expect(CTFontGetSize(text.font(at: Self.chapter.range("large").lowerBound)) == 23)  // 19 x 1.2, rounded
        #expect(CTFontGetSize(text.font(at: Self.chapter.range("huge").lowerBound)) == 29)  // clamped to 1.5
        #expect(CTFontGetSize(text.font(at: Self.chapter.range("almost").lowerBound)) == 19)  // within the tolerance
        #expect(CTFontGetSize(text.font(at: Self.chapter.range("body").lowerBound)) == 19)
        // Strong, and the book's bold, keep their weight at the new size.
        for name in ["strongLarge", "boldLarge"] {
            let font = text.font(at: Self.chapter.range(name).lowerBound)
            #expect(CTFontGetSize(font) == 25, "\(name)")  // 19 x 1.3, rounded
            #expect(CTFontGetSymbolicTraits(font).contains(.traitBold), "\(name)")
        }
        // The user's size sets it: at 24 pt, 1.2 is 29 pt.
        let larger = Fixture.formatted(Self.chapter.content, size: 24)
        #expect(CTFontGetSize(larger.font(at: Self.chapter.range("large").lowerBound)) == 29)
    }

    @Test func aHeadingKeepsTheReadersSize() {
        var chapter = FormattedChapter()
        chapter.paragraph("第一章", name: "heading", .heading(level: 2), .textScale(1.5))
        chapter.paragraph(Fixture.passages[0])
        let text = Fixture.formatted(chapter.content)
        #expect(CTFontGetSize(text.font(at: 0)) == 24)  // 19 x 1.25, rounded: h2
    }

    @Test func boldTextKeepsItsWeightInTheBooksSizes() {
        let regular = Fixture.formatted(Self.chapter.content)
        let bold = Fixture.formatted(Self.chapter.content, boldText: true)
        let offset = Self.chapter.range("large").lowerBound
        #expect(CTFontGetSize(bold.font(at: offset)) == 23)
        #expect(
            CTFontCopyPostScriptName(bold.font(at: offset)) as String
                == CTFontCopyPostScriptName(bold.font(at: Self.chapter.range("body").lowerBound)) as String)
        #expect(
            CTFontCopyPostScriptName(bold.font(at: offset)) as String
                != CTFontCopyPostScriptName(regular.font(at: offset)) as String)
    }

    /// The book's bold and italic are set as strong and emphasis are (the size kept, Bold
    /// Text's weight beneath), only while its formatting is shown; strong and emphasis are
    /// set either way.
    @Test(arguments: [false, true])
    func boldAndItalicAreSetAsStrongAndEmphasisAre(boldText: Bool) {
        // English, so the system font has a slant.
        var chapter = FormattedChapter()
        chapter.paragraph("A plain sentence opens the chapter, set in the body face.", name: "body")
        chapter.paragraph("The book sets ", marked: "these words", name: "bold", .bold, after: " heavier than the rest.")
        chapter.paragraph("The document marks ", marked: "these words", name: "strong", .strong, after: " as strong.")
        chapter.paragraph("The book slants ", marked: "this phrase", name: "italic", .italic, after: " a little.")
        chapter.paragraph("The document marks ", marked: "this phrase", name: "emphasis", .emphasis, after: " as emphasis.")
        chapter.paragraph("And ", marked: "both at once", name: "both", .bold, .italic, after: " for good measure.")
        func name(_ font: CTFont) -> String { CTFontCopyPostScriptName(font) as String }
        func traits(_ font: CTFont) -> CTFontSymbolicTraits { CTFontGetSymbolicTraits(font) }
        func weight(_ font: CTFont) -> Double {
            ((CTFontCopyTraits(font) as? [CFString: Any])?[kCTFontWeightTrait] as? NSNumber)?.doubleValue ?? 0
        }

        let on = Fixture.formatted(chapter.content, boldText: boldText)
        let off = Fixture.formatted(chapter.content, shows: false, boldText: boldText)
        let body = on.font(at: chapter.range("body").lowerBound)
        let bold = on.font(at: chapter.range("bold").lowerBound)
        let italic = on.font(at: chapter.range("italic").lowerBound)
        let both = on.font(at: chapter.range("both").lowerBound)
        #expect(name(bold) == name(on.font(at: chapter.range("strong").lowerBound)))
        #expect(name(italic) == name(on.font(at: chapter.range("emphasis").lowerBound)))
        #expect(traits(italic).contains(.traitItalic) && traits(both).contains(.traitItalic))
        if !boldText {
            #expect(traits(bold).contains(.traitBold) && !traits(body).contains(.traitBold))
            #expect(traits(both).contains(.traitBold) && !traits(italic).contains(.traitBold))
        }
        // Heavier than the text they are in, Bold Text's heavier body too.
        #expect(weight(bold) > weight(body), "\(name(bold)) on \(name(body))")
        #expect(weight(both) > weight(italic), "\(name(both)) on \(name(italic))")
        #expect([bold, italic, both].allSatisfy { CTFontGetSize($0) == CTFontGetSize(body) })
        // The text around them is the body's.
        #expect(name(on.font(at: chapter.range("bold").upperBound)) == name(body))

        // Off: the body's face, while strong and emphasis stay.
        for place in ["bold", "italic", "both"] {
            #expect(name(off.font(at: chapter.range(place).lowerBound)) == name(body), "\(place)")
        }
        #expect(name(off.font(at: chapter.range("strong").lowerBound)) == name(on.font(at: chapter.range("strong").lowerBound)))
        #expect(
            name(off.font(at: chapter.range("emphasis").lowerBound))
                == name(on.font(at: chapter.range("emphasis").lowerBound)))
        #expect(off.string.isEqual(to: Fixture.formatted(chapter.structureOnly, shows: false, boldText: boldText).string))
    }

    @Test func underlineAndStrikethroughAreMarked() {
        let text = Fixture.formatted(Self.chapter.content)
        let underline = Self.chapter.range("underline")
        var range = NSRange()
        let style = text.string.attribute(.coreTextUnderlineStyle, at: underline.lowerBound, effectiveRange: &range)
        #expect((style as? NSNumber)?.int32Value == CTUnderlineStyle.single.rawValue)
        #expect(range == NSRange(underline))
        let struck = Self.chapter.range("struck")
        #expect(text.string.attribute(.readerStrikethrough, at: struck.lowerBound, effectiveRange: &range) as? Bool == true)
        #expect(range == NSRange(struck))
        #expect(text.string.attribute(.readerStrikethrough, at: underline.lowerBound, effectiveRange: nil) == nil)
    }

    /// A superscript is smaller and raised to the top of the line, so the line is no taller;
    /// a subscript is smaller and lowered.
    @Test func scriptsAreSmallerAndMoved() {
        let text = Fixture.formatted(Self.chapter.content)
        let superscript = Self.chapter.range("superscript").lowerBound
        let body = text.font(at: Self.chapter.range("body").lowerBound)
        let raised = text.font(at: superscript)
        #expect(abs(CTFontGetSize(raised) - 19 * 0.7) < 0.001)
        let rise = text.string.attribute(.coreTextBaselineOffset, at: superscript, effectiveRange: nil) as! CGFloat
        #expect(abs(rise - CTFontGetAscent(body) * 0.3) < 0.001)
        let subscriptOffset = Self.chapter.range("subscript").lowerBound
        #expect(abs(CTFontGetSize(text.font(at: subscriptOffset)) - 19 * 0.7) < 0.001)
        let drop = text.string.attribute(.coreTextBaselineOffset, at: subscriptOffset, effectiveRange: nil) as! CGFloat
        #expect(drop < 0)

        // The line with the superscript is as tall as the same line without it.
        let paragraph = text.paragraphRange(containing: superscript)
        let plain = Fixture.formatted(Self.chapter.structureOnly)
        func ascent(_ text: ChapterText) -> CGFloat {
            let line = CTLineCreateWithAttributedString(text.string.attributedSubstring(from: NSRange(paragraph)))
            var ascent: CGFloat = 0
            CTLineGetTypographicBounds(line, &ascent, nil, nil)
            return ascent
        }
        #expect(abs(ascent(text) - ascent(plain)) < 0.01)
    }

    @Test func alignmentAndIndentSetTheParagraph() {
        let text = Fixture.formatted(Self.chapter.content)
        let center = text.paragraphStyle(at: Self.chapter.range("center").lowerBound)
        #expect(center.alignment == .center)
        #expect(center.firstLineHeadIndent == 0)
        let trailing = text.paragraphStyle(at: Self.chapter.range("trailing").lowerBound)
        #expect(trailing.alignment == .right)
        #expect(trailing.firstLineHeadIndent == 0)
        // Leading (and justified) text follows the user's justification and indent.
        let leading = text.paragraphStyle(at: Self.chapter.range("leading").lowerBound)
        #expect(leading.alignment == .justified)
        #expect(leading.firstLineHeadIndent == 38)
        let flush = text.paragraphStyle(at: Self.chapter.range("flush").lowerBound)
        #expect(flush.alignment == .justified)
        #expect(flush.firstLineHeadIndent == 0)
        // A centered heading keeps its spacing.
        let heading = text.paragraphStyle(at: 0)
        #expect(heading.alignment == .center)
        #expect(heading.paragraphSpacingBefore == 14)
        // The whole paragraph, "\n" included, has the one style.
        var range = NSRange()
        _ = text.string.attribute(.paragraphStyle, at: Self.chapter.range("center").lowerBound, effectiveRange: &range)
        #expect(range == NSRange(Self.chapter.range("center").lowerBound..<(Self.chapter.range("center").upperBound + 1)))
    }

    @Test func aRightToLeftBookAlignsTrailingToTheLeft() {
        var chapter = FormattedChapter()
        chapter.paragraph("שלום עולם", name: "trailing", .alignment(.trailing))
        let text = ChapterText(
            content: chapter.content, appearance: ReaderAppearance(), palette: Fixture.palette, language: "he")
        #expect(text.paragraphStyle(at: 0).alignment == .left)
        #expect(text.style.isRightToLeft)
    }

    @Test func aQuotationIsInsetWithARule() throws {
        let text = Fixture.formatted(Self.chapter.content)
        for name in ["quote1", "quote2"] {
            let style = text.paragraphStyle(at: Self.chapter.range(name).lowerBound)
            #expect(style.headIndent == 29)  // 19 x 1.5, rounded
            #expect(style.firstLineHeadIndent == 67)  // the indent, 38, inset
            #expect(style.tailIndent == 0)
            #expect(style.alignment == .justified)
        }
        let quote = try #require(text.blocks.first { if case .quote = $0.kind { true } else { false } })
        #expect(quote.range == Self.chapter.range("quote1").lowerBound..<(Self.chapter.range("quote2").upperBound + 1))
        #expect(quote.leadingOffset == 0)
        guard case .quote(let rule) = quote.kind else { return }
        let palette = Fixture.palette
        #expect(rule == palette.background.mixed(with: palette.text, share: ReaderPalette.bookRuleShare).cgColor)
    }

    @Test func aBoxIsInsetOnBothSidesAndSetApart() throws {
        let text = Fixture.formatted(Self.chapter.content)
        let plain = Fixture.formatted(Self.chapter.structureOnly)
        let first = text.paragraphStyle(at: Self.chapter.range("box1").lowerBound)
        let last = text.paragraphStyle(at: Self.chapter.range("boxRed").lowerBound)
        let body = plain.paragraphStyle(at: Self.chapter.range("box1").lowerBound)
        for style in [first, last] {
            #expect(style.headIndent == 19)
            #expect(style.tailIndent == -19)
            #expect(style.firstLineHeadIndent == 57)  // the indent, 38, inset
        }
        #expect(first.paragraphSpacingBefore == body.paragraphSpacingBefore + 10)  // 19 x 0.5, rounded
        #expect(first.paragraphSpacing == body.paragraphSpacing)
        #expect(last.paragraphSpacing == body.paragraphSpacing + 10)
        let box = try #require(text.blocks.first { if case .box = $0.kind { true } else { false } })
        let boxEnd = text.paragraphRange(containing: Self.chapter.range("boxRed").lowerBound).upperBound + 1
        #expect(box.range == Self.chapter.range("box1").lowerBound..<boxEnd)
        guard case .box(let fill, let frame) = box.kind else { return }
        let palette = Fixture.palette
        #expect(fill.alpha > 0 && fill.alpha <= ReaderPalette.bookBoxTintShare)
        #expect(frame == palette.bookRuleColor(accent: ReaderColor(hex: 0x008080), increasedContrast: false).cgColor)
    }

    /// Paragraphs marked one by one are one block; a block in another is inset from it.
    @Test func blocksMergeAndNest() throws {
        var chapter = FormattedChapter()
        for index in 0..<6 { chapter.paragraph(Fixture.passages[index], name: "p\(index)") }
        chapter.block(.block(.quote, accent: nil), from: "p0", to: "p0")
        chapter.block(.block(.quote, accent: nil), from: "p1", to: "p1")
        chapter.block(.block(.box, accent: nil), from: "p2", to: "p5")
        chapter.block(.block(.quote, accent: nil), from: "p3", to: "p4")
        let text = Fixture.formatted(chapter.content)
        #expect(text.blocks.count == 3)
        let quote = text.blocks[0]
        #expect(quote.range == 0..<(chapter.range("p1").upperBound + 1))
        let inner = text.blocks[2]
        #expect(inner.range == chapter.range("p3").lowerBound..<(chapter.range("p4").upperBound + 1))
        #expect(inner.leadingOffset == 19)
        #expect(inner.trailingOffset == 19)
        let nested = text.paragraphStyle(at: chapter.range("p3").lowerBound)
        #expect(nested.headIndent == 48)  // the box's 19 and the quotation's 29
        #expect(nested.tailIndent == -19)
        // A box without an accent has no frame.
        guard case .box(_, let frame) = text.blocks[1].kind else {
            Issue.record("not a box")
            return
        }
        #expect(frame == nil)
    }

    /// A quotation that ends a box and one just after the box are two: merged, the one
    /// quotation would cross the box, its rule running out of it at the column's edge.
    @Test func aBlockIsNotMergedWithOneOutsideTheBlockItIsIn() throws {
        var chapter = FormattedChapter()
        for index in 0..<4 { chapter.paragraph(Fixture.passages[index], name: "p\(index)") }
        chapter.block(.block(.box, accent: nil), from: "p0", to: "p1")
        chapter.block(.block(.quote, accent: nil), from: "p1", to: "p1")
        chapter.block(.block(.quote, accent: nil), from: "p2", to: "p3")
        let text = Fixture.formatted(chapter.content)
        // Whole paragraphs, "\n" included (the last has none).
        func paragraphs(_ first: String, _ last: String) -> Range<Int> {
            chapter.range(first).lowerBound..<min(chapter.range(last).upperBound + 1, text.length)
        }
        try #require(text.blocks.count == 3)
        let ranges = text.blocks.map(\.range)
        #expect(ranges == [paragraphs("p0", "p1"), paragraphs("p1", "p1"), paragraphs("p2", "p3")])
        // The first quotation is in the box; the second stands alone after it.
        #expect(text.blocks[1].leadingOffset == 19)
        #expect(text.blocks[2].leadingOffset == 0)
        #expect(text.paragraphStyle(at: chapter.range("p1").lowerBound).headIndent == 48)
        #expect(text.paragraphStyle(at: chapter.range("p2").lowerBound).headIndent == 29)

        // The mirror: a quotation, then a box that opens with one.
        var mirror = FormattedChapter()
        for index in 0..<4 { mirror.paragraph(Fixture.passages[index], name: "p\(index)") }
        mirror.block(.block(.quote, accent: nil), from: "p0", to: "p0")
        mirror.block(.block(.box, accent: nil), from: "p1", to: "p2")
        mirror.block(.block(.quote, accent: nil), from: "p1", to: "p1")
        let mirrored = Fixture.formatted(mirror.content)
        try #require(mirrored.blocks.count == 3)
        #expect(mirrored.blocks.map(\.range.lowerBound) == [0, mirror.range("p1").lowerBound, mirror.range("p1").lowerBound])
        #expect(mirrored.blocks[0].range.upperBound == mirror.range("p0").upperBound + 1)
        #expect(mirrored.blocks.map(\.leadingOffset) == [0, 0, 19])

        // Quotations side by side in one box are still one.
        var inBox = FormattedChapter()
        for index in 0..<4 { inBox.paragraph(Fixture.passages[index], name: "p\(index)") }
        inBox.block(.block(.box, accent: nil), from: "p0", to: "p3")
        inBox.block(.block(.quote, accent: nil), from: "p1", to: "p1")
        inBox.block(.block(.quote, accent: nil), from: "p2", to: "p2")
        let joined = Fixture.formatted(inBox.content)
        try #require(joined.blocks.count == 2)
        #expect(joined.blocks[1].range == inBox.range("p1").lowerBound..<(inBox.range("p2").upperBound + 1))
    }

    /// The colors in boxes one in another are fitted to their tints laid over each other,
    /// as they are drawn: four deep on a light theme, the tint asks more than the marks do.
    @Test(arguments: [ReaderTheme.paper, .parchment])
    func colorsInNestedBoxesAreFittedToTheStackedTint(theme: ReaderTheme) {
        var chapter = FormattedChapter()
        let blue = ReaderColor(hex: 0x4169E1)
        for depth in 1...4 {
            chapter.paragraph("盒子里的", marked: "蓝字", name: "depth\(depth)", .color(blue), after: Fixture.passages[depth])
        }
        for depth in 1...4 {
            chapter.block(.block(.box, accent: nil), from: "depth\(depth)", to: "depth4")
        }
        let text = Fixture.formatted(chapter.content, theme: theme)
        #expect(text.blocks.count == 4)
        let palette = theme.palette
        for depth in 1...4 {
            let tint = palette.bookBoxTint(depth: depth)
            let expected = palette.fittedBookColor(blue, on: [tint], increasedContrast: false)
            #expect(text.color(at: chapter.range("depth\(depth)").lowerBound) == expected.cgColor, "depth \(depth)")
            #expect(ReaderPalette.contrast(expected, tint) >= 4.5, "depth \(depth)")
        }
        let deepest = palette.fittedBookColor(blue, on: [palette.bookBoxTint(depth: 4)], increasedContrast: false)
        #expect(deepest != palette.fittedBookColor(blue, on: [palette.bookBoxTint], increasedContrast: false))
    }

    /// A set-off paragraph is set in the book's direction, where its rule and inset are,
    /// whatever its first letter: Hebrew quoted in an English book, English in a Hebrew one.
    @Test func aSetOffParagraphIsSetInTheBooksDirection() {
        let hebrew = Array(repeating: "זהו משפט לדוגמה בעברית.", count: 6).joined(separator: " ")
        let english = "NovelHere " + hebrew
        for (language, quoted) in [("en", hebrew), ("he", english)] {
            var chapter = FormattedChapter()
            chapter.paragraph(quoted, name: "quote", .block(.quote, accent: nil))
            chapter.paragraph(quoted, name: "trailing", .alignment(.trailing))
            chapter.paragraph(quoted, name: "body")
            let text = ChapterText(
                content: chapter.content, appearance: ReaderAppearance(), palette: Fixture.palette, language: language)
            let quote = text.paragraphStyle(at: chapter.range("quote").lowerBound)
            #expect(quote.baseWritingDirection == (language == "he" ? .rightToLeft : .leftToRight))
            #expect(text.paragraphStyle(at: chapter.range("trailing").lowerBound).baseWritingDirection == quote.baseWritingDirection)
            // The body is set as before.
            #expect(text.paragraphStyle(at: chapter.range("body").lowerBound).baseWritingDirection == .natural)
        }
    }

    /// A picture alone in a set-off paragraph keeps the whole column and its centering.
    @Test func aPictureAloneInABoxKeepsItsStyle() {
        var chapter = FormattedChapter()
        chapter.paragraph(Fixture.passages[0], name: "before")
        chapter.paragraph("\u{FFFC}", name: "picture")
        chapter.paragraph(Fixture.passages[1], name: "after")
        chapter.block(.block(.box, accent: nil), from: "picture", to: "picture")
        var content = chapter.content
        content.attachments = [.init(utf16Offset: chapter.range("picture").lowerBound, resourceName: "a.png")]
        let text = ChapterText(
            content: content, appearance: ReaderAppearance(), palette: Fixture.palette,
            pictureSizes: ["a.png": CGSize(width: 300, height: 200)])
        let style = text.paragraphStyle(at: chapter.range("picture").lowerBound)
        #expect(style.alignment == .center)
        #expect(style.headIndent == 0 && style.tailIndent == 0)
        #expect(style.paragraphSpacingBefore == 10 && style.paragraphSpacing == 14 + 10)
        #expect(text.blocks.count == 1)
    }

    /// The layout's identity: the switch and the runs that move characters are in it; the
    /// theme and Increase Contrast, which only color, are not.
    @Test func theLayoutKeyHoldsWhatMovesCharacters() {
        let on = Fixture.formatted(Self.chapter.content)
        #expect(on.layoutKey != Fixture.formatted(Self.chapter.content, shows: false).layoutKey)
        #expect(on.layoutKey == Fixture.formatted(Self.chapter.content, theme: .black).layoutKey)
        #expect(on.layoutKey == Fixture.formatted(Self.chapter.content, increasedContrast: true).layoutKey)
        // Colors and lines move nothing.
        var recolored = Self.chapter.content
        recolored.styleRuns = recolored.styleRuns.map { run in
            guard case .color = run.kind else { return run }
            return ChapterContent.StyleRun(range: run.range, kind: .color(ReaderColor(hex: 0x00FF00)))
        }
        #expect(Fixture.formatted(recolored).layoutKey == on.layoutKey)
        // A size does.
        var resized = Self.chapter.content
        resized.styleRuns.append(ChapterContent.StyleRun(range: 5..<9, kind: .textScale(1.4)))
        #expect(Fixture.formatted(resized).layoutKey != on.layoutKey)
        // Off, only the structure counts.
        let off = Fixture.formatted(Self.chapter.content, shows: false)
        #expect(Fixture.formatted(resized, shows: false).layoutKey == off.layoutKey)
        // The book's bold and italic move characters too (their glyphs are wider or
        // narrower), and only while shown.
        for kind in [ChapterContent.StyleRun.Kind.bold, .italic] {
            var marked = Self.chapter.content
            marked.styleRuns.append(ChapterContent.StyleRun(range: 5..<9, kind: kind))
            #expect(Fixture.formatted(marked).layoutKey != on.layoutKey, "\(kind)")
            #expect(Fixture.formatted(marked, shows: false).layoutKey == off.layoutKey, "\(kind)")
        }

        // A block's accent decides whether boxes side by side are one, which moves the
        // paragraphs between them.
        func boxes(_ second: UInt32) -> ChapterContent {
            var chapter = FormattedChapter()
            chapter.paragraph(Fixture.passages[0], name: "p0")
            chapter.paragraph(Fixture.passages[1], name: "p1")
            chapter.block(.block(.box, accent: ReaderColor(hex: 0x008080)), from: "p0", to: "p0")
            chapter.block(.block(.box, accent: ReaderColor(hex: second)), from: "p1", to: "p1")
            return chapter.content
        }
        let one = Fixture.formatted(boxes(0x008080))
        let two = Fixture.formatted(boxes(0x8B2B22))
        #expect(one.paragraphStyle(at: 0).paragraphSpacing != two.paragraphStyle(at: 0).paragraphSpacing)
        #expect(one.layoutKey != two.layoutKey)
    }

    /// A theme change sets the book's colors anew: nothing kept from the theme before.
    @Test func anotherThemeRecolors() {
        let red = Self.chapter.range("red").lowerBound
        let paper = Fixture.formatted(Self.chapter.content, theme: .paper)
        let dark = Fixture.formatted(Self.chapter.content, theme: .dark)
        #expect(paper.color(at: red) != dark.color(at: red))
        #expect(Fixture.formatted(Self.chapter.content, theme: .paper).color(at: red) == paper.color(at: red))
        guard case .box(let paperFill, _) = paper.blocks[1].kind, case .box(let darkFill, _) = dark.blocks[1].kind else {
            Issue.record("not a box")
            return
        }
        #expect(paperFill != darkFill)
    }
}
