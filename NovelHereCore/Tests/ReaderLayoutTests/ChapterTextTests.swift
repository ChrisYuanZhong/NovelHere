import CoreGraphics
import CoreModel
import CoreText
import Foundation
import ImageIO
import Testing
@testable import ReaderLayout

/// A chapter set in the reader's type (PLAN 4.5): CoreText's attributes, headings from the
/// style runs, indent and justification from the appearance, images, and the sentence and
/// paragraph a long-press selects.
@Suite struct ChapterTextTests {
    /// The offset of the first character of the first body paragraph.
    static let bodyOffset = "故乡\n".utf16.count + 3

    @Test func bodyCarriesCoreTextAttributes() throws {
        let text = Fixture.text()
        let attributes = text.string.attributes(at: Self.bodyOffset, effectiveRange: nil)
        let font = try #require(attributes[.font].map { $0 as! CTFont })
        #expect(CTFontGetSize(font) == 19)
        let color = try #require(attributes[.coreTextForegroundColor].map { $0 as! CGColor })
        #expect(color == Fixture.palette.text.cgColor)
        let paragraph = try #require(attributes[.paragraphStyle] as? PlatformParagraphStyle)
        #expect(paragraph.firstLineHeadIndent == 38)
        #expect(paragraph.alignment == .justified)
        #expect(paragraph.lineSpacing == 9)  // 19 x 0.45, rounded
        #expect(paragraph.paragraphSpacing == 14)  // 19 x 0.75, rounded
        #expect(text.string.string == text.text)
        #expect(text.backgroundColor == Fixture.palette.background.cgColor)
        // The book declares no language; its chapter is Chinese.
        #expect(attributes[.coreTextLanguage] as? String == "zh-Hans")
        let chinese = ChapterText(
            content: Fixture.chapter(), appearance: ReaderAppearance(), palette: Fixture.palette, language: "zh-CN")
        #expect(chinese.string.attribute(.coreTextLanguage, at: Self.bodyOffset, effectiveRange: nil) as? String == "zh-CN")
    }

    @Test func fontScaleMultipliesSizeAndSpacing() throws {
        let text = Fixture.text(fontScale: 1.5)
        let attributes = text.string.attributes(at: Self.bodyOffset, effectiveRange: nil)
        #expect(CTFontGetSize(attributes[.font] as! CTFont) == 28.5)
        let paragraph = try #require(attributes[.paragraphStyle] as? PlatformParagraphStyle)
        #expect(paragraph.lineSpacing == 13)  // 28.5 x 0.45, rounded
        #expect(paragraph.firstLineHeadIndent == 57)
    }

    @Test func headingsAreLargerBoldAndSetApart() throws {
        let text = Fixture.text()
        let attributes = text.string.attributes(at: 0, effectiveRange: nil)
        let font = attributes[.font] as! CTFont
        #expect(CTFontGetSize(font) == 27)  // 19 x 1.4, rounded
        #expect(CTFontGetSymbolicTraits(font).contains(.traitBold))
        let paragraph = try #require(attributes[.paragraphStyle] as? PlatformParagraphStyle)
        #expect(paragraph.firstLineHeadIndent == 0)
        #expect(paragraph.alignment == .natural)
        #expect(paragraph.paragraphSpacingBefore == 14)
    }

    @Test func strongIsBoldAndKeepsTheSizeOfItsHeading() {
        let content = ChapterContent(
            title: "T", text: "第一章 故乡\n正文正文正文",
            styleRuns: [
                .init(range: 4..<6, kind: .strong), .init(range: 0..<6, kind: .heading(level: 2)),
                .init(range: 7..<9, kind: .strong),
            ])
        let text = Fixture.text(content)
        let inHeading = text.string.attribute(.font, at: 4, effectiveRange: nil) as! CTFont
        #expect(CTFontGetSize(inHeading) == 24)  // 19 x 1.25, rounded
        let inBody = text.string.attribute(.font, at: 7, effectiveRange: nil) as! CTFont
        #expect(CTFontGetSize(inBody) == 19)
        #expect(CTFontGetSymbolicTraits(inBody).contains(.traitBold))
        let plain = text.string.attribute(.font, at: 10, effectiveRange: nil) as! CTFont
        #expect(!CTFontGetSymbolicTraits(plain).contains(.traitBold))
    }

    @Test func aHeadingRunInsideAParagraphStylesTheWholeParagraph() {
        // CoreText needs one paragraph style per paragraph.
        let content = ChapterContent(title: "T", text: "前言标题\n正文", styleRuns: [.init(range: 1..<3, kind: .heading(level: 1))])
        let text = Fixture.text(content)
        var range = NSRange()
        _ = text.string.attribute(
            .paragraphStyle, at: 1, longestEffectiveRange: &range, in: NSRange(location: 0, length: text.length))
        #expect(range == NSRange(location: 0, length: 5))
    }

    @Test(arguments: [(true, true), (false, false), (true, false), (false, true)])
    func indentAndJustificationFollowTheAppearance(indents: Bool, justifies: Bool) throws {
        let appearance = ReaderAppearance(indentsFirstLine: indents, justifies: justifies)
        let text = Fixture.text(appearance: appearance)
        let column = Fixture.phone.textRect.width
        let frame = PageFrame(text: text, page: Page(range: 0..<text.length), spec: Fixture.phone)
        let paragraphStarts = Set(text.paragraphs.starts)
        var sawNarrowLine = false
        for (index, line) in frame.lines.enumerated() {
            let isHeading = line.range.lowerBound == 0
            let startsParagraph = paragraphStarts.contains(line.range.lowerBound)
            let expectedX: CGFloat = startsParagraph && indents && !isHeading ? 38 : 0
            #expect(frame.origins[index].x == expectedX, "line \(index)")
            let endsParagraph = line.range.upperBound == text.length || units(text)[line.range.upperBound - 1] == 0x0A
            guard !endsParagraph, !isHeading else { continue }
            let width = line.rect.width + frame.origins[index].x
            if justifies {
                #expect(abs(width - column) < 0.5, "line \(index) is \(width) of \(column)")
            } else if column - width > 0.5 {
                sawNarrowLine = true
            }
        }
        #expect(justifies || sawNarrowLine)
    }

    /// CoreText's own line breaking keeps Chinese punctuation where it belongs (禁则): no
    /// line begins with a closing mark and none ends with an opening one, whatever the
    /// width.
    @Test func chineseLinesNeverBeginWithClosingPunctuation() {
        let closing = Set("，。、；：！？）」』”’》】…".utf16)
        let opening = Set("（「『“‘《【".utf16)
        let text = Fixture.text(Fixture.chapter(repeats: 2))
        let all = units(text)
        var lineCount = 0
        for width in stride(from: 160, through: 420, by: 13) {
            let spec = PageSpec(size: CGSize(width: CGFloat(width), height: 100_000), insets: PageInsets())
            let frame = PageFrame(text: text, page: Page(range: 0..<text.length), spec: spec)
            for line in frame.lines where line.range.count > 1 {
                lineCount += 1
                #expect(!closing.contains(all[line.range.lowerBound]), "width \(width) at \(line.range)")
                var last = line.range.upperBound - 1
                if all[last] == 0x0A { last -= 1 }
                #expect(!opening.contains(all[last]), "width \(width) at \(line.range)")
            }
        }
        #expect(lineCount > 1_000)
    }

    @Test func sentencesAreTheListeningSides() {
        let text = Fixture.text()
        let sentences = SentenceSplitter().sentences(in: text.text)
        for sentence in sentences {
            #expect(text.sentenceRange(containing: sentence.range.lowerBound) == sentence.range)
            #expect(text.sentenceRange(containing: sentence.range.upperBound - 1) == sentence.range)
        }
        // A "\n" belongs to the sentence after it; past the end is the last sentence.
        let newline = units(text).firstIndex(of: 0x0A)!
        #expect(text.sentenceRange(containing: newline)?.lowerBound == newline + 1)
        #expect(text.sentenceRange(containing: text.length + 5) == sentences.last?.range)
    }

    @Test func paragraphRangeLeavesTheNewlineOut() {
        let text = Fixture.text()
        let first = Fixture.passages[0].utf16.count
        let start = "故乡\n".utf16.count
        #expect(text.paragraphRange(containing: 0) == 0..<2)
        #expect(text.paragraphRange(containing: 2) == 0..<2)  // its "\n"
        #expect(text.paragraphRange(containing: start + 5) == start..<(start + first))
        let lastStart = text.length - Fixture.passages.last!.utf16.count
        #expect(text.paragraphRange(containing: text.length + 3) == lastStart..<text.length)
    }

    @Test func imagesAreKeptByOffsetAndAMissingOneTakesNoRoom() throws {
        let content = ChapterContent(
            title: "T", text: "图前\n\u{FFFC}\n图后\u{FFFC}",
            attachments: [
                .init(utf16Offset: 3, resourceName: "a.png", altText: "A map"),
                .init(utf16Offset: 7, resourceName: "missing.png"),
                .init(utf16Offset: 1, resourceName: "a.png"),  // not a placeholder: ignored
            ])
        let picture = Fixture.image(width: 40, height: 30)
        let text = Fixture.text(content, images: ["a.png": picture])
        #expect(text.pictures == [3: ChapterPicture(name: "a.png", pixelSize: CGSize(width: 40, height: 30), altText: "A map")])
        #expect(text.attachments.map(\.offset) == [3, 7])
        #expect(text.attachments[0].isAlone && !text.attachments[1].isAlone)
        let missingFont = text.string.attribute(.font, at: 7, effectiveRange: nil) as! CTFont
        #expect(CTFontGetSize(missingFont) == 1)
        let centered = try #require(text.string.attribute(.paragraphStyle, at: 3, effectiveRange: nil) as? PlatformParagraphStyle)
        #expect(centered.alignment == .center)
        #expect(centered.firstLineHeadIndent == 0)
        // Laid out, the missing one has no width.
        let frame = PageFrame(text: text, page: Page(range: 0..<text.length), spec: Fixture.phone)
        #expect(frame.highlightRects(for: 7..<8).isEmpty)
        #expect(frame.highlightRects(for: 3..<4).first?.width == 40)
    }

    @Test func aPageWithoutRoomStillHasAColumn() {
        let spec = PageSpec(size: .zero, insets: PageInsets(top: 10, left: 10, bottom: 10, right: 10))
        #expect(spec.textRect == CGRect(x: 10, y: 10, width: PageSpec.minimumTextSide, height: PageSpec.minimumTextSide))
        #expect(Fixture.phone.textRect == CGRect(x: 20, y: 68, width: 362, height: 756))
    }

    @Test func layoutKeyChangesWithLayoutOnly() {
        let base = Fixture.text()
        #expect(Fixture.text(appearance: ReaderAppearance(themes: ReaderThemes(both: .black), keepsScreenOn: true, pageTurn: .curl)).layoutKey == base.layoutKey)
        #expect(Fixture.text(size: 20).layoutKey != base.layoutKey)
        #expect(Fixture.text(fontScale: 1.1).layoutKey != base.layoutKey)
        #expect(Fixture.text(appearance: ReaderAppearance(lineSpacing: 0.6)).layoutKey != base.layoutKey)
        #expect(Fixture.text(Fixture.chapter(title: "别的")).layoutKey != base.layoutKey)
        // The same text with other runs (a book restyled at launch, decision 70).
        var restyled = Fixture.chapter()
        restyled.styleRuns.append(.init(range: 4..<8, kind: .strong))
        #expect(Fixture.text(restyled).layoutKey != base.layoutKey)
    }

    /// Scroll and Scroll (Infinite) set the text as the pages do (the column is the page's
    /// text width, `ColumnLayoutJob`), so switching among the five page turns never lays a
    /// chapter out again.
    @Test(arguments: [PageTurn.curl, .none, .scroll, .infiniteScroll])
    func everyPageTurnSharesTheLayout(_ turn: PageTurn) {
        let slide = Fixture.text(appearance: ReaderAppearance(pageTurn: .slide))
        #expect(Fixture.text(appearance: ReaderAppearance(pageTurn: turn)).layoutKey == slide.layoutKey)
    }

    @Test func anUnavailableFontFallsBackToTheSystemsAndSaysSo() {
        let missing = Fixture.text(appearance: ReaderAppearance(font: .imported(postScriptName: "NoSuchFont-Regular")))
        let system = Fixture.text()
        #expect(missing.style.fontName == system.style.fontName)
        #expect(missing.layoutKey.fontName == system.layoutKey.fontName)
        let family = Fixture.text(appearance: ReaderAppearance(font: .family("Menlo")))
        #expect(CTFontCopyFamilyName(family.style.body) as String == "Menlo")
        #expect(family.layoutKey != system.layoutKey)
    }

    /// A Chinese book's system font is PingFang (bold headings too), so “ ” are its forms
    /// and not the Latin ones of the UI's system font; other languages keep the system font.
    @Test func chineseBooksAreSetInPingFang() {
        func name(_ language: String?) -> String {
            CTFontCopyPostScriptName(TextStyle.font(.system, size: 19, language: language)) as String
        }
        #expect(name("zh-CN") == "PingFangSC-Regular")
        #expect(name("zh") == "PingFangSC-Regular")
        #expect(name("zh-Hant") == "PingFangTC-Regular")
        #expect(name("zh-TW") == "PingFangTC-Regular")
        #expect(!name("en").hasPrefix("PingFang"))
        #expect(!name(nil).hasPrefix("PingFang"))
        let chinese = ChapterText(
            content: Fixture.chapter(), appearance: ReaderAppearance(), palette: Fixture.palette, language: "zh-CN")
        #expect(chinese.style.fontName == "PingFangSC-Regular")
        #expect((CTFontCopyPostScriptName(chinese.style.heading(level: 1)) as String).hasPrefix("PingFangSC-"))
        #expect(CTFontGetSymbolicTraits(chinese.style.heading(level: 1)).contains(.traitBold))
        let picked = ChapterText(
            content: Fixture.chapter(), appearance: ReaderAppearance(font: .family("Menlo")), palette: Fixture.palette,
            language: "zh-CN")
        #expect(CTFontCopyFamilyName(picked.style.body) as String == "Menlo")
    }

    @Test func decodedImagesAreCappedAndUpright() throws {
        let source = Fixture.image(width: 300, height: 200)
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, source, nil)
        #expect(CGImageDestinationFinalize(destination))
        let decoded = try #require(ChapterText.decodeImage(data as Data, maxPixelSize: 150))
        #expect(decoded.width == 150 && decoded.height == 100)
        #expect(ChapterText.decodeImage(Data("not an image".utf8), maxPixelSize: 100) == nil)
    }

    /// A chapter is laid out with its pictures' sizes read from their headers: the same
    /// sizes the decoded bitmaps have, so a page drawn once they arrive keeps its lines.
    @Test func pictureSizesAreTheDecodedSizes() throws {
        for (width, height, limit) in [(300, 200, 150.0), (300, 200, 1000.0), (199, 401, 100.0), (1, 900, 64.0)] {
            let data = NSMutableData()
            let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(destination, Fixture.image(width: width, height: height), nil)
            #expect(CGImageDestinationFinalize(destination))
            let decoded = try #require(ChapterText.decodeImage(data as Data, maxPixelSize: limit))
            let size = try #require(ChapterText.imagePixelSize(data as Data, maxPixelSize: limit))
            #expect(size == CGSize(width: decoded.width, height: decoded.height), "\(width)x\(height) at \(limit)")
        }
        #expect(ChapterText.imagePixelSize(Data("not an image".utf8), maxPixelSize: 100) == nil)
    }
}
