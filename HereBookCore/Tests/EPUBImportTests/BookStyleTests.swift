import Foundation
import Testing
import CoreModel
@testable import EPUBImport

/// The book's formatting as style runs (decision 70): the cascade, the dominance rules and
/// what each property becomes.
@Suite struct BookStyleTests {
    /// Most of every document: the text the reference style is taken from.
    static let body = String(repeating: "<p>Ordinary body text, which most of this chapter is made of.</p>", count: 4)

    // MARK: Cascade

    @Test func specificityBeatsSourceOrder() throws {
        let document = try styled("p.x { color: #0000ff } .x { color: #ff0000 } p { color: #000000 }",
                                  Self.body + "<p class='x'>special</p>")
        #expect(document.kinds(at: "special") == [color(0x0000FF)])
    }

    @Test func laterRulesWinAtEqualSpecificity() throws {
        let document = try styled(".x { color: #ff0000 } .y { color: #00ff00 }", Self.body + "<p class='y x'>special</p>")
        #expect(document.kinds(at: "special") == [color(0x00FF00)])
    }

    @Test func styleAttributesBeatRulesAndImportantBeatsBoth() throws {
        let document = try styled(
            "#a { color: #00ff00 } .b { color: #ff0000 !important }",
            Self.body + "<p id='a' style='color: #0000ff'>inline</p><p id='a2' class='b' style='color: #0000ff'>important</p>"
                + "<p class='b' style='color: #00ffff !important'>both</p>")
        #expect(document.kinds(at: "inline") == [color(0x0000FF)])
        #expect(document.kinds(at: "important") == [color(0xFF0000)])
        #expect(document.kinds(at: "both") == [color(0x00FFFF)])
    }

    @Test func colorIsInheritedAndCanBeReset() throws {
        let document = try styled(
            ".box { color: #800000 } .box .plain { color: initial } .box .same { color: inherit }",
            Self.body + "<div class='box'><p>outer <span class='plain'>reset</span> <em class='same'>kept</em></p></div>")
        #expect(document.kinds(at: "outer").contains(color(0x800000)))
        #expect(document.kinds(at: "kept").contains(color(0x800000)))
        #expect(!document.kinds(at: "reset").contains { if case .color = $0 { true } else { false } })
    }

    @Test func currentColorIsTheElementsOwnColor() throws {
        let document = try styled(".q { color: #123456; border-left: 2px solid currentColor }",
                                  Self.body + "<div class='q'><p>ruled</p></div>")
        #expect(document.kinds(at: "ruled").contains(.block(.quote, accent: ReaderColor(hex: 0x123456))))
    }

    @Test func remIsMeasuredFromTheRoot() throws {
        let document = try styled("html { font-size: 10px } p { font-size: 16px } .r { font-size: 1.2rem }",
                                  Self.body + "<p><span class='r'>rem</span></p>")
        #expect(document.kinds(at: "rem") == [.textScale(0.75)])
    }

    @Test func emAndPercentAreMeasuredFromTheParent() {
        let em = computedStyle("body { font-size: 20px } p { font-size: 1.5em } span { font-size: 50% }",
                               path: [("html", nil), ("body", nil), ("p", nil), ("span", nil)])
        #expect(em.fontSize == 15)
    }

    // MARK: Dominance

    @Test func whatEveryParagraphHasMakesNoRuns() throws {
        let document = try styled("p { color: #333; font-size: 1.1em; font-family: serif; line-height: 1.6 }",
                                  Self.body + "<p>One more.</p>")
        #expect(document.formattingRuns.isEmpty)
    }

    @Test func theReferenceIsWhatMostCharactersHave() throws {
        let document = try styled(".blue { color: #0000ff } .red { color: #ff0000 }",
                                  "<div class='blue'>\(Self.body)</div><p>black</p><p class='red'>red</p>")
        #expect(document.kinds(at: "Ordinary").isEmpty)
        #expect(document.kinds(at: "black") == [color(0x000000)])
        #expect(document.kinds(at: "red") == [color(0xFF0000)])
    }

    @Test func aDocumentWithOnlyAHeadingIsMeasuredAgainstTheBody() throws {
        let document = try styled("body { color: #222222 } h1 { color: #b50a02 }", "<h1>第一卷</h1>")
        #expect(document.kinds(at: "第一卷") == [color(0xB50A02)])
    }

    @Test func headingsKeepTheirColorsButNeverTheirSizes() throws {
        let document = try styled("h2 { color: #b50a02; font-size: 2em } h2 .small { font-size: 0.5em }",
                                  "<h2>Chapter <span class='small'>One</span></h2>" + Self.body)
        #expect(document.kinds(at: "Chapter") == [color(0xB50A02)])
        #expect(document.kinds(at: "One") == [color(0xB50A02)])
    }

    // MARK: Sizes

    @Test func sizesAreRelativeToTheBodyTextWithinToleranceAndRange() throws {
        let document = try styled("""
            p { font-size: 15.52px }
            .near { font-size: 1.05em } .note { font-size: 0.8em } .huge { font-size: 3em } .tiny { font-size: 0.5em }
            .px { font-size: 12.416px } .pt { font-size: 9.312pt } .keyword { font-size: xx-large }
            .smaller { font-size: smaller }
            """, Self.body + """
            <p><span class='near'>near</span> <span class='note'>note</span> <span class='huge'>huge</span>
            <span class='tiny'>tiny</span> <span class='px'>pixels</span> <span class='pt'>points</span>
            <span class='keyword'>keyword</span> <span class='smaller'>smaller</span> <big>big</big> <small>little</small></p>
            """)
        #expect(document.kinds(at: "near").isEmpty)
        #expect(document.kinds(at: "note") == [.textScale(0.8)])
        #expect(document.kinds(at: "huge") == [.textScale(1.5)])
        #expect(document.kinds(at: "tiny") == [.textScale(0.75)])
        #expect(document.kinds(at: "pixels") == [.textScale(0.8)])
        #expect(document.kinds(at: "points") == [.textScale(0.8)])
        #expect(document.kinds(at: "keyword") == [.textScale(1.5)])
        #expect(document.kinds(at: "smaller") == [.textScale(0.833)])
        #expect(document.kinds(at: "big") == [.textScale(1.2)])
        #expect(document.kinds(at: "little") == [.textScale(0.833)])
    }

    // MARK: Emphasis and strong, decorations, position

    /// Emphasis and strong are the elements' alone, as before the book's styles were read:
    /// the reader draws them with Book Formatting off too, so no sheet adds or removes any.
    @Test func emphasisAndStrongAreTheElementsWhateverTheSheetsSay() throws {
        let document = try styled("""
            .bold { font-weight: bold } .six { font-weight: 600 } b.plain { font-weight: normal }
            .slant { font-style: oblique } em.upright { font-style: normal } .light { font-weight: lighter }
            h2 { font-style: italic }
            """, Self.body + """
            <p>a <b>strong</b><span class='bold'>css</span> <span class='six'>six</span>
            <b class='plain'>plain</b> <span class='slant'>slant</span> <em class='upright'>upright</em>
            <b>outer <span class='light'>light</span></b></p><h2>Heading</h2>
            """)
        let text = document.text
        let strong = document.styleRuns.filter { $0.kind == .strong }.compactMap { text.substring(utf16Range: $0.range) }
        #expect(strong == ["strong", "plain", "outer light"])
        let emphasis = document.styleRuns.filter { $0.kind == .emphasis }.compactMap { text.substring(utf16Range: $0.range) }
        #expect(emphasis == ["upright"])
    }

    @Test func boldInALightBodyIsStillStrong() throws {
        let document = try styled("body { font-weight: 300 }", Self.body + "<p>a <b>bold</b> and <strong>strongword</strong></p>")
        #expect(document.kinds(at: "bold") == [.strong])
        #expect(document.kinds(at: "strongword") == [.strong])
    }

    @Test func italicAndBoldDefaultsOfOtherElementsAreNotEmphasis() throws {
        let document = try convert(xhtml(body: Self.body + """
            <p>— <cite>Hamlet</cite></p><table><tr><th>Year</th></tr></table><p><dfn>term</dfn> <var>x</var></p>
            <address>An address</address>
            """))
        #expect(!document.styleRuns.contains { $0.kind == .emphasis || $0.kind == .strong })
        // A header cell is centered, as a browser draws it: the book's formatting.
        #expect(Set(document.kinds(at: "Year")) == [.alignment(.center), .noIndent])
    }

    /// A reset sheet (`font: inherit` on every element) leaves emphasis and strong as they are.
    @Test func aResetSheetKeepsEmphasisAndStrong() throws {
        let document = try styled(
            "html, body, div, span, p, em, strong, b, i, sub, sup { margin: 0; font: inherit; vertical-align: baseline }",
            Self.body + "<p><em>emph</em> <i>ital</i> <b>bold</b> <strong>s</strong> x<sup>2</sup></p>")
        #expect(document.kinds(at: "emph") == [.emphasis])
        #expect(document.kinds(at: "ital") == [.emphasis])
        #expect(document.kinds(at: "bold") == [.strong])
        #expect(document.styleRuns.filter { $0.kind == .strong }.count == 2)
        // In a browser the reset sets <sup> on the baseline at the body's size.
        #expect(!document.styleRuns.contains { $0.kind == .superscript })
    }

    @Test func oneElementMakesOneRunAcrossItsSpaces() throws {
        let document = try styled("", Self.body + "<p>a <em>very <strong>bold</strong> idea</em> b <u>one</u> <u>two</u></p>")
        let text = document.text
        let runs = document.formattingRuns.map { "\($0.kind):\(text.substring(utf16Range: $0.range) ?? "")" }
        #expect(runs == ["emphasis:very bold idea", "strong:bold", "underline:one", "underline:two"])
    }

    @Test func decorationsReachTheDescendants() throws {
        let document = try styled(".u { text-decoration: underline } .none { text-decoration: none } .s { text-decoration-line: line-through }",
                                  Self.body + """
            <p><span class='u'>under <span class='none'>still</span></span> <ins>inserted</ins> <s>sss</s>
            <strike>strike</strike> <del>deleted</del> <span class='s'>cssline</span></p>
            """)
        #expect(document.kinds(at: "under still") == [.underline])
        #expect(document.kinds(at: "inserted") == [.underline])
        for word in ["sss", "strike", "deleted", "cssline"] {
            #expect(document.kinds(at: word) == [.strikethrough], "\(word)")
        }
    }

    @Test func raisedAndLoweredText() throws {
        let document = try styled(".fn { vertical-align: super } .base { vertical-align: baseline }",
                                  Self.body + "<p>x<sup>2 <span class='base'>in</span></sup> H<sub>2</sub>O<span class='fn'>[1]</span></p>")
        #expect(document.kinds(at: "2 in") == [.superscript])
        #expect(document.kinds(at: "[1]") == [.superscript])
        let lowered = try #require(document.range(of: "H2O")).lowerBound + 1
        #expect(document.styleRuns.contains { $0.kind == .subscript && $0.range == lowered..<(lowered + 1) })
    }

    /// normalize.css keeps `sup` and `sub` on the baseline and moves them with relative
    /// positioning instead; every browser draws them raised and lowered.
    @Test func textMovedByRelativePositioningIsRaisedOrLowered() throws {
        let document = try styled("""
            sub, sup { font-size: 75%; line-height: 0; position: relative; vertical-align: baseline }
            sup { top: -0.5em } sub { bottom: -0.25em }
            .up { position: relative; bottom: 0.4em } .nudge { position: relative; top: -1px }
            .far { position: absolute; top: -1em } .pct { position: relative; top: -50% }
            .block { position: relative; top: -1em }
            """, Self.body + """
            <p>note<sup>12</sup> H<sub>2</sub>O <span class='up'>up</span> <span class='nudge'>nudged</span>
            <span class='far'>far</span> <span class='pct'>pct</span></p><p class='block'>a block</p>
            """)
        #expect(Set(document.kinds(at: "12")) == [.superscript, .textScale(0.75)])
        let lowered = try #require(document.range(of: "H2O")).lowerBound + 1
        #expect(document.styleRuns.contains { $0.kind == .subscript && $0.range == lowered..<(lowered + 1) })
        #expect(document.kinds(at: "up") == [.superscript])
        for word in ["nudged", "far", "pct", "a block"] {
            #expect(document.kinds(at: word).isEmpty, "\(word)")
        }
    }

    // MARK: Paragraphs

    @Test func onlyCenterAndTrailingAlignmentAreKept() throws {
        let document = try styled("""
            .c { text-align: center } .r { text-align: right } .e { text-align: end } .l { text-align: left }
            .j { text-align: justify } .wrap { text-align: center }
            """, Self.body + """
            <p class='c'>centered</p><p class='r'>right</p><p class='e'>end</p><p class='l'>left</p><p class='j'>justified</p>
            <div class='wrap'><p>inherited</p></div>
            """)
        #expect(Set(document.kinds(at: "centered")) == [.alignment(.center), .noIndent])
        #expect(Set(document.kinds(at: "right")) == [.alignment(.trailing), .noIndent])
        #expect(Set(document.kinds(at: "end")) == [.alignment(.trailing), .noIndent])
        #expect(document.kinds(at: "left").isEmpty)
        #expect(document.kinds(at: "justified").isEmpty)
        #expect(Set(document.kinds(at: "inherited")) == [.alignment(.center), .noIndent])
    }

    @Test func flushParagraphsAreMarkedOnlyWhenTheBodyIsIndented() throws {
        let indented = try styled("p { text-indent: 2em } p.flush { text-indent: 0 } p.hang { text-indent: -1em }",
                                  Self.body + "<p class='flush'>flush</p><p class='hang'>hanging</p>")
        #expect(indented.kinds(at: "flush") == [.noIndent])
        #expect(indented.kinds(at: "hanging") == [.noIndent])
        #expect(indented.kinds(at: "Ordinary").isEmpty)
        let flat = try styled("p.flush { text-indent: 0 }", Self.body + "<p class='flush'>flush</p>")
        #expect(flat.formattingRuns.isEmpty)
    }

    @Test func paragraphKindsCoverWholeParagraphs() throws {
        let document = try styled(".c { text-align: center }", Self.body + "<p class='c'>one<br/>two <b>three</b></p>")
        let range = try #require(document.range(of: "one\ntwo three"))
        #expect(document.styleRuns.contains { $0.kind == .alignment(.center) && $0.range == range })
    }

    // MARK: Blocks

    @Test func quotationsByMarkupRuleOrMargin() throws {
        let document = try styled("""
            .song { border-left: 3px solid #c0392b; background-color: rgba(245, 245, 245, 0.8); font-style: italic }
            .indent { margin-left: 2em } .padded { padding-left: 30px } .slight { margin-left: 1em }
            """, Self.body + """
            <blockquote><p>quoted</p></blockquote><div class='song'><p>sung</p><p>verse</p></div>
            <div class='indent'><p>indented</p></div><div class='padded'><p>padded</p></div><div class='slight'><p>slight</p></div>
            """)
        #expect(document.kinds(at: "quoted") == [.block(.quote, accent: nil)])
        #expect(document.kinds(at: "sung\nverse") == [.block(.quote, accent: ReaderColor(hex: 0xC0392B))])
        #expect(document.kinds(at: "indented") == [.block(.quote, accent: nil)])
        #expect(document.kinds(at: "padded") == [.block(.quote, accent: nil)])
        #expect(document.kinds(at: "slight").isEmpty)
    }

    @Test func indentedListsTablesAndFiguresAreNotQuotations() throws {
        let document = try styled("""
            ul { padding-left: 2em } ol { margin-left: 2em } dl { margin-left: 3em } pre { margin-left: 2em }
            figure { margin-left: 40px } table { margin-left: 2em } ul.framed { border: 1px solid #0000ff }
            """, Self.body + """
            <ul><li>one</li><li>two</li></ul><ol><li>three</li></ol><dl><dt>term</dt><dd>meaning</dd></dl>
            <pre>code</pre><figure><p>figure</p></figure><table><tr><td>cell</td></tr></table>
            <ul class='framed'><li>framed</li></ul>
            """)
        for word in ["one\ntwo\nthree", "term", "meaning", "code", "figure", "cell"] {
            #expect(document.kinds(at: word).isEmpty, "\(word)")
        }
        #expect(document.kinds(at: "framed") == [.block(.box, accent: ReaderColor(hex: 0x0000FF))])
    }

    @Test func aMarginEveryParagraphHasSetsNothingOff() throws {
        let document = try styled("p { margin-left: 2em } .more { margin-left: 4em }",
                                  Self.body + "<p>also</p><p class='more'>more</p>")
        #expect(document.kinds(at: "also").isEmpty)
        #expect(document.kinds(at: "more") == [.block(.quote, accent: nil)])
    }

    @Test func boxesByFrameOrTint() throws {
        let document = try styled("""
            .frame { border: 1px solid #ddd; background-color: #f9f9f9 } .tint { background: #f5f5dc }
            .white { background-color: #fff } .clear { background-color: transparent }
            .open { border-top: 1px solid red; border-bottom: 1px solid red } .hidden { border: 0 solid red }
            .styleless { border-width: 2px; border-color: red } span.note { display: block; border: 1px solid #00f }
            span.inline { border: 1px solid #00f; background: yellow }
            """, Self.body + """
            <div class='frame'><p>framed</p></div><div class='tint'><p>tinted</p></div><div class='white'><p>white</p></div>
            <div class='clear'><p>clear</p></div><div class='open'><p>open</p></div><div class='hidden'><p>hidden</p></div>
            <div class='styleless'><p>styleless</p></div><span class='note'><p>spanned</p></span>
            <p>an <span class='inline'>inline</span> one</p>
            """)
        #expect(document.kinds(at: "framed") == [.block(.box, accent: ReaderColor(hex: 0xDDDDDD))])
        #expect(document.kinds(at: "tinted") == [.block(.box, accent: nil)])
        #expect(document.kinds(at: "spanned") == [.block(.box, accent: ReaderColor(hex: 0x0000FF))])
        for word in ["white", "clear", "open", "hidden", "styleless", "inline"] {
            #expect(document.kinds(at: word).isEmpty, "\(word)")
        }
    }

    @Test func aWrapperAroundTheWholeChapterIsLayout() throws {
        let document = try styled(".page { background: #eee; margin-left: 3em; border-left: 1px solid red }",
                                  "<div class='page'>\(Self.body)</div>")
        #expect(document.formattingRuns.isEmpty)
        // A <blockquote> is a quotation however much of the chapter it holds.
        let quoted = try styled("", "<blockquote>\(Self.body)</blockquote>")
        #expect(quoted.formattingRuns.map(\.kind) == [.block(.quote, accent: nil)])
    }

    @Test func headingsAndTableCellsAreNeverSetOff() throws {
        let document = try styled("h2 { border-left: 3px solid red } td { border: 1px solid #000; background: #eee }",
                                  "<h2>Title</h2>" + Self.body + "<table><tr><td>cell</td></tr></table>")
        #expect(!document.styleRuns.contains { if case .block = $0.kind { true } else { false } })
    }

    // MARK: Presentational HTML

    @Test func presentationalHTML() throws {
        let document = try styled("", Self.body + """
            <p><font color="#ff0000">red</font> <font color="00ff00">green</font> <font size="5">five</font>
            <font size="+1">plus</font> <font size="-2">minus</font> <font face="Kai">face</font></p>
            <center>centered</center><p align="right">right</p><div align="center"><p>inside</p></div>
            <h3 align="center">Heading</h3>
            """)
        #expect(document.kinds(at: "red") == [color(0xFF0000)])
        #expect(document.kinds(at: "green") == [color(0x00FF00)])
        #expect(document.kinds(at: "five") == [.textScale(1.5)])
        #expect(document.kinds(at: "plus") == [.textScale(1.2)])
        #expect(document.kinds(at: "minus") == [.textScale(0.75)])
        #expect(document.kinds(at: "face").isEmpty)
        #expect(Set(document.kinds(at: "centered")) == [.alignment(.center), .noIndent])
        #expect(Set(document.kinds(at: "right")) == [.alignment(.trailing), .noIndent])
        #expect(Set(document.kinds(at: "inside")) == [.alignment(.center), .noIndent])
        #expect(document.kinds(at: "Heading") == [.alignment(.center)])
    }

    @Test func aTablesAlignPlacesTheTableNotItsText() throws {
        let document = try styled("", Self.body + """
            <table align='center'><tr><td>Name of the thing</td><td>Its long description here</td></tr>
            <tr><td align='center'>centered cell</td></tr><caption align='right'>caption</caption></table>
            """)
        #expect(document.kinds(at: "Name of the thing").isEmpty)
        #expect(document.kinds(at: "Its long description here").isEmpty)
        #expect(document.kinds(at: "caption").isEmpty)
        #expect(Set(document.kinds(at: "centered cell")) == [.alignment(.center), .noIndent])
    }

    @Test func styleSheetsBeatPresentationalHints() throws {
        let document = try styled("font { color: #0000ff } p.left { text-align: left }",
                                  Self.body + "<p><font color='red'>blue</font></p><p class='left' align='center'>left</p>")
        #expect(document.kinds(at: "blue") == [color(0x0000FF)])
        #expect(document.kinds(at: "left").isEmpty)
    }

    // MARK: Style elements

    @Test func styleElementsHonorTheirMediaAndType() throws {
        let document = try convert(xhtml(head: """
            <style media="print">.a { color: #ff0000 }</style>
            <style type="text/less">.b { color: #ff0000 }</style>
            <style>@media print { .c { color: #ff0000 } } @media screen { .d { color: #0000ff } }</style>
            """, body: Self.body + "<p class='a'>aaa</p><p class='b'>bbb</p><p class='c'>ccc</p><p class='d'>ddd</p>"))
        for word in ["aaa", "bbb", "ccc"] {
            #expect(document.kinds(at: word).isEmpty, "\(word)")
        }
        #expect(document.kinds(at: "ddd") == [color(0x0000FF)])
    }

    @Test func displayNoneTextStaysInTheText() throws {
        let plain = try convert(xhtml(body: Self.body + "<p class='gone'>hidden words</p>"))
        let document = try styled(".gone { display: none }", Self.body + "<p class='gone'>hidden words</p>")
        #expect(document.text == plain.text)
        #expect(document.text.contains("hidden words"))
    }

    @Test func withoutAnyStylesTheElementsGiveWhatTheyAlwaysGave() throws {
        let document = try convert(xhtml(body: "<h1>Title</h1><p>a <b>b</b> <i>i</i> <strong>s</strong> <em>e</em></p>"))
        #expect(document.styleRuns.map(\.kind) == [.heading(level: 1), .strong, .emphasis, .strong, .emphasis])
    }
}
