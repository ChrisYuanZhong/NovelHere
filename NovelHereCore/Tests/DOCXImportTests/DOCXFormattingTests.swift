import CoreModel
import Foundation
import Testing
@testable import DOCXImport

/// Decision 70: only what differs from the document's own body style becomes a run.
@Suite struct DOCXFormattingTests {
    @Test func uniformBodyStyleMakesNoRuns() throws {
        // Every paragraph in dark gray at 11.5 points: the body, not formatting.
        let gray = "<w:color w:val=\"333333\"/><w:sz w:val=\"23\"/>"
        let body = (1...4).map { p(r("Paragraph \($0) of the story.", gray)) }.joined()
        let chapter = try DOCXBuilder(body: body).open().chapter(at: 0)
        #expect(chapter.styleRuns.isEmpty)
    }

    @Test func dominantStyleIsTheOneCoveringMostText() throws {
        let body = [
            p(r("Most of the text is set in this size and color.", "<w:sz w:val=\"24\"/><w:color w:val=\"1F1F1F\"/>")),
            p(r("A little", "<w:sz w:val=\"36\"/><w:color w:val=\"1F1F1F\"/>")),
            p(r("tiny", "<w:sz w:val=\"12\"/>")),
        ].joined()
        let chapter = try DOCXBuilder(body: body).open().chapter(at: 0)
        #expect(chapter.texts(of: .textScale(1.5)) == ["A little"])
        #expect(chapter.texts(of: .textScale(0.75)) == ["tiny"])
        // "tiny" has no color of its own: automatic, which cannot be told apart from the body's.
        #expect(!chapter.styleRuns.contains { if case .color = $0.kind { true } else { false } })
    }

    @Test func boldBodyMakesNoStrongRuns() throws {
        let body = [p(r("All of this is bold.", "<w:b/>")), p(r("So is this, mostly", "<w:b/>") + r(" but not this."))].joined()
        let chapter = try DOCXBuilder(body: body).open().chapter(at: 0)
        #expect(chapter.texts(of: .strong).isEmpty)
    }

    @Test func togglesTakeTheirValue() throws {
        let body = p(r("plain", "<w:b w:val=\"0\"/><w:i w:val=\"false\"/>") + r(" bold", "<w:b w:val=\"1\"/>")
            + r(" italic", "<w:iCs/>") + r(" both", "<w:b/><w:bCs w:val=\"0\"/><w:i w:val=\"on\"/>")
            + r(" struck", "<w:dstrike/>") + r(" more plain text to be the body"))
        let chapter = try DOCXBuilder(body: body).open().chapter(at: 0)
        #expect(chapter.texts(of: .strong) == ["bold", "both"])
        #expect(chapter.texts(of: .emphasis) == ["italic both"])
        #expect(chapter.texts(of: .strikethrough) == ["struck"])
    }

    @Test func adjacentRunsOfOneLookMakeOneStyleRun() throws {
        let body = p(r("one ", "<w:i/>") + r("two", "<w:i/><w:b/>") + r(" three", "<w:i/>") + r(" and the body text."))
        let chapter = try DOCXBuilder(body: body).open().chapter(at: 0)
        #expect(chapter.texts(of: .emphasis) == ["one two three"])
        #expect(chapter.texts(of: .strong) == ["two"])
    }

    @Test func unindentedBodyGetsNoNoIndentRuns() throws {
        let body = [para("First."), para("Second."), para("Indented.", properties: "<w:ind w:firstLine=\"420\"/>")].joined()
        let chapter = try DOCXBuilder(body: body).open().chapter(at: 0)
        #expect(chapter.texts(of: .noIndent).isEmpty)
    }

    @Test func indentedBodyMarksItsFlushParagraphs() throws {
        let indent = "<w:ind w:firstLineChars=\"200\" w:firstLine=\"420\"/>"
        let body = [
            para("First.", properties: indent), para("Second.", properties: indent),
            para("Hanging.", properties: "<w:ind w:left=\"420\" w:hanging=\"420\"/>"), para("Flush."),
            para("Centered.", properties: "<w:jc w:val=\"center\"/>" + indent), para("Right.", properties: "<w:jc w:val=\"right\"/>" + indent),
            para("Justified.", properties: "<w:jc w:val=\"both\"/>" + indent),
        ].joined()
        let chapter = try DOCXBuilder(body: body).open().chapter(at: 0)
        #expect(chapter.texts(of: .noIndent) == ["Hanging.\nFlush."])
        #expect(chapter.texts(of: .alignment(.center)) == ["Centered."])
        #expect(chapter.texts(of: .alignment(.trailing)) == ["Right."])
        #expect(!chapter.styleRuns.contains { $0.kind == .alignment(.justified) || $0.kind == .alignment(.leading) })
    }

    @Test func linesAfterALineBreakAreFlushInAnIndentedBody() throws {
        // Only a paragraph's first line takes the first-line indent; Shift+Enter lines do not.
        let indent = "<w:ind w:firstLine=\"420\"/>"
        let body = [
            para("First paragraph of the letter.", properties: indent),
            p(r("Line one") + "<w:r><w:br/></w:r>" + r("Line two") + "<w:r><w:br/></w:r>" + r("Line three"), properties: indent),
            para("Last paragraph.", properties: indent),
        ].joined()
        let chapter = try DOCXBuilder(body: body).open().chapter(at: 0)
        #expect(chapter.paragraphs == ["First paragraph of the letter.", "Line one", "Line two", "Line three", "Last paragraph."])
        #expect(chapter.texts(of: .noIndent) == ["Line two\nLine three"])
    }

    @Test func listLevelIndentationCounts() throws {
        // The body is indented by its style; the list's own level hangs its items.
        var builder = DOCXBuilder(body: [
            para("Body text, indented."), para("More body text."),
            para("Item", properties: "<w:numPr><w:ilvl w:val=\"0\"/><w:numId w:val=\"1\"/></w:numPr>"),
            para("Indented item", properties: "<w:numPr><w:ilvl w:val=\"0\"/><w:numId w:val=\"1\"/></w:numPr><w:ind w:firstLine=\"420\" w:hanging=\"0\"/>"),
        ].joined())
        builder.styles = """
            <w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/>\
            <w:pPr><w:ind w:firstLineChars="200"/></w:pPr></w:style>
            """
        builder.numbering = """
            <w:abstractNum w:abstractNumId="0"><w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="decimal"/>\
            <w:lvlText w:val="%1."/><w:pPr><w:ind w:left="420" w:hanging="420"/></w:pPr></w:lvl></w:abstractNum>
            <w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num>
            """
        let chapter = try builder.open().chapter(at: 0)
        #expect(chapter.paragraphs == ["Body text, indented.", "More body text.", "1. Item", "2. Indented item"])
        #expect(chapter.texts(of: .noIndent) == ["1. Item"])
    }

    @Test func bodyAlignmentIsLeftToTheReader() throws {
        // A collection set centered throughout: the body follows the reader's alignment, and
        // only a paragraph set otherwise is marked.
        var builder = DOCXBuilder(body: [
            para("The tide comes in,"), para("the tide goes out,"), para("and we remain"), para("upon the shore."),
            para("Left alone.", properties: "<w:jc w:val=\"left\"/>"), para("R. Hale", properties: "<w:jc w:val=\"right\"/>"),
        ].joined())
        builder.styles = """
            <w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/>\
            <w:pPr><w:jc w:val="center"/></w:pPr></w:style>
            """
        let chapter = try builder.open().chapter(at: 0)
        #expect(chapter.texts(of: .alignment(.center)).isEmpty)
        #expect(chapter.texts(of: .alignment(.trailing)) == ["R. Hale"])
        #expect(!chapter.styleRuns.contains { $0.kind == .alignment(.leading) })
    }

    @Test func unstatedSizeIsWordsTenPoints() throws {
        // No styles part: Word sets text no level sizes at 10 points (20 half-points).
        let body = p(r("Most of the text says no size at all, ") + r("Big", "<w:sz w:val=\"40\"/>") + r(" and ")
            + r("same", "<w:sz w:val=\"20\"/>") + r(" and the rest of the body."))
        let chapter = try DOCXBuilder(body: body).open().chapter(at: 0)
        #expect(chapter.texts(of: .textScale(1.5)) == ["Big"])
        #expect(chapter.styleRuns.count == 1)
    }

    @Test func consecutiveQuoteParagraphsAreOneBlock() throws {
        var builder = DOCXBuilder(body: [
            para("Body text before the quote."),
            para("First quoted line.", style: "Quote"), para("Second quoted line.", style: "Quote"),
            para("Body text after."),
        ].joined())
        builder.styles = SampleDocument.styles
        let chapter = try builder.open().chapter(at: 0)
        #expect(chapter.texts(of: .block(.quote, accent: nil)) == ["First quoted line.\nSecond quoted line."])
    }

    /// ECMA-376 17.7.3: a character style's italic turns over its italic paragraph style's,
    /// so Emphasis inside a Quote is upright, as Word draws it; the run's own italic sets it
    /// outright, and outside a quotation Emphasis is italic.
    @Test func aCharacterStyleTogglesWhatTheParagraphStyleSets() throws {
        let emphasis = "<w:r><w:rPr><w:rStyle w:val=\"Emphasis\"/></w:rPr><w:t>stressed</w:t></w:r>"
        let direct = "<w:r><w:rPr><w:rStyle w:val=\"Emphasis\"/><w:i/></w:rPr><w:t>slanted</w:t></w:r>"
        var builder = DOCXBuilder(body: [
            para("Body text before the quote, long enough to be the body."),
            p(r("Quoted ") + emphasis + r(" and ") + direct + r(" words."), style: "Quote"),
            p(r("Body ") + emphasis + r(" text after the quote, long enough to be the body.")),
        ].joined())
        builder.styles = SampleDocument.styles
        let chapter = try builder.open().chapter(at: 0)
        #expect(chapter.texts(of: .emphasis) == ["Quoted", "and slanted words.", "stressed"])
    }

    @Test func styleChainsAreFollowedAndLoopsCut() throws {
        var builder = DOCXBuilder(body: [
            p(r("Looping") + r(" style", ""), style: "LoopA"), para("Plain body text here."),
            p("<w:r><w:rPr><w:rStyle w:val=\"Deep\"/></w:rPr><w:t>deep</w:t></w:r>" + r(" end.")),
        ].joined())
        builder.styles = """
            <w:style w:type="paragraph" w:styleId="LoopA"><w:name w:val="Loop A"/><w:basedOn w:val="LoopB"/><w:rPr><w:i/></w:rPr></w:style>
            <w:style w:type="paragraph" w:styleId="LoopB"><w:name w:val="Loop B"/><w:basedOn w:val="LoopA"/><w:rPr><w:b/></w:rPr></w:style>
            <w:style w:type="character" w:styleId="Base"><w:name w:val="Base"/><w:rPr><w:u w:val="single"/></w:rPr></w:style>
            <w:style w:type="character" w:styleId="Deep"><w:name w:val="Deep"/><w:basedOn w:val="Base"/><w:rPr><w:strike/></w:rPr></w:style>
            """
        let chapter = try builder.open().chapter(at: 0)
        #expect(chapter.texts(of: .emphasis) == ["Looping style"])
        #expect(chapter.texts(of: .strong) == ["Looping style"])
        #expect(chapter.texts(of: .underline) == ["deep"])
        #expect(chapter.texts(of: .strikethrough) == ["deep"])
    }

    @Test func fieldsSpanningParagraphsKeepTheirResult() throws {
        let begin = "<w:r><w:fldChar w:fldCharType=\"begin\"/></w:r>"
        let separate = "<w:r><w:fldChar w:fldCharType=\"separate\"/></w:r>"
        let end = "<w:r><w:fldChar w:fldCharType=\"end\"/></w:r>"
        let body = [
            p(begin + "<w:r><w:instrText>TOC \\o</w:instrText></w:r>" + separate + r("Contents line one")),
            p(r("Contents line two") + end),
            p(begin + "<w:r><w:instrText>IF</w:instrText></w:r>" + begin + "<w:r><w:instrText>PAGE</w:instrText></w:r>"
                + separate + r("3") + end + "<w:r><w:instrText> = 3 </w:instrText></w:r>" + separate + r("yes") + end),
            para("After."),
        ].joined()
        let chapter = try DOCXBuilder(body: body).open().chapter(at: 0)
        #expect(chapter.paragraphs == ["Contents line one", "Contents line two", "yes", "After."])
    }

    @Test func unbalancedFieldsDoNotCrash() throws {
        let body = [
            p("<w:r><w:fldChar w:fldCharType=\"end\"/></w:r>" + r("Shown.")),
            p("<w:r><w:fldChar w:fldCharType=\"separate\"/></w:r>" + r("Also shown.")),
            p(String(repeating: "<w:r><w:fldChar w:fldCharType=\"begin\"/></w:r>", count: 100) + r("Hidden in instructions.")),
        ].joined()
        let chapter = try DOCXBuilder(body: body).open().chapter(at: 0)
        #expect(chapter.paragraphs == ["Shown.", "Also shown."])
    }

    @Test func hiddenParagraphStyleDropsItsText() throws {
        var builder = DOCXBuilder(body: para("Seen.") + para("Unseen.", style: "Hidden"))
        builder.styles = "<w:style w:type=\"paragraph\" w:styleId=\"Hidden\"><w:name w:val=\"Hidden\"/><w:rPr><w:vanish/></w:rPr></w:style>"
        #expect(try builder.open().chapter(at: 0).text == "Seen.")
    }

    @Test func mathTextIsKept() throws {
        let body = p(r("Area is ") + "<m:oMath><m:r><m:t>πr</m:t></m:r><m:sSup><m:e><m:r><m:t>x</m:t></m:r></m:e></m:sSup></m:oMath>" + r("."))
        #expect(try DOCXBuilder(body: body).open().chapter(at: 0).text == "Area is πrx.")
    }
}
