import CoreModel
import Foundation
import Testing
@testable import PDFImport

/// The reflow rules on lines written down directly, without PDFKit.
@Suite struct RuleTests {
    static let body = PDFTextStyle(size: 10)

    /// A line of body text at a baseline, 10 pt, about 5 pt a character.
    static func line(_ text: String, x: Double = 50, y: Double, width: Double? = nil, style: PDFTextStyle = body) -> PDFTextLine {
        let length = text.utf16.count
        let measured = width ?? Double(length) * 5
        return PDFTextLine(
            text: text, box: PDFBox(x: x, y: y - 2.5, width: measured, height: style.size), spans: [PDFTextSpan(range: 0..<length, style: style)])
    }

    static func page(_ lines: [PDFTextLine], index: Int = 0) -> PDFPageText {
        PDFPageText(index: index, width: 400, height: 600, lines: lines)
    }

    static func paragraphs(_ pages: [PDFPageText], outline: [OutlineEntry] = []) throws -> [String] {
        let contents = try PDFAnalysis.analyze(pages: pages, outline: outline)
        return contents.paragraphs.map(\.text)
    }

    /// Full lines of a 300-point measure from x = 50, with filler lines so the page's edges
    /// can be measured.
    static let full = 300.0

    // MARK: Paragraph breaks

    @Test func indentedLinesOfDialogueAreParagraphsEach() throws {
        let lines = [
            Self.line("The keeper looked up from the ledger and frowned at the window glass.", y: 500, width: Self.full),
            Self.line("The rain had not stopped since noon and showed no sign of stopping.", y: 488, width: Self.full),
            Self.line("\"Yes,\" she said.", x: 65, y: 476, width: 80),
            Self.line("\"No,\" he said.", x: 65, y: 464, width: 70),
            Self.line("\"Then we wait,\" she said, and sat down by the stove with her book and", x: 65, y: 452, width: Self.full - 15),
            Self.line("waited for the storm to pass over the harbor and out to the open sea.", y: 440, width: Self.full),
            Self.line("Nothing more was said.", y: 428, width: 110),
        ]
        #expect(try Self.paragraphs([Self.page(lines)]) == [
            "The keeper looked up from the ledger and frowned at the window glass. The rain had not stopped since noon and showed no sign of stopping.",
            "\"Yes,\" she said.",
            "\"No,\" he said.",
            "\"Then we wait,\" she said, and sat down by the stove with her book and waited for the storm to pass over the harbor and out to the open sea. Nothing more was said.",
        ])
    }

    /// A quotation set in from both sides stays one paragraph, marked as a quote block; the
    /// text around it is two.
    @Test func setOffBlocksStayWhole() throws {
        let lines = [
            Self.line("She read the inscription over the door of the old station house aloud:", y: 500, width: Self.full),
            Self.line("Here the keepers kept the light for those at sea, and those at", x: 80, y: 488, width: Self.full - 60),
            Self.line("sea kept faith with the keepers, through every storm and calm.", x: 80, y: 476, width: Self.full - 60),
            Self.line("Then she closed the door behind her and went down to the harbor.", y: 464, width: Self.full - 40),
            Self.line("The fishing boats were already coming in from their morning work.", y: 452, width: Self.full),
            Self.line("They would be home by noon.", y: 440, width: 130),
        ]
        let contents = try PDFAnalysis.analyze(pages: [Self.page(lines)], outline: [])
        #expect(contents.paragraphs.map(\.runs) == [
            [], [ChapterContent.StyleRun(range: 0..<contents.paragraphs[1].length, kind: .block(.quote, accent: nil))], [], [],
        ])
        #expect(contents.paragraphs.map(\.text) == [
            "She read the inscription over the door of the old station house aloud:",
            "Here the keepers kept the light for those at sea, and those at sea kept faith with the keepers, through every storm and calm.",
            "Then she closed the door behind her and went down to the harbor.",
            "The fishing boats were already coming in from their morning work. They would be home by noon.",
        ])
    }

    /// Lines of body text set in from the column before a quotation's lines.
    static func filler(_ count: Int, from y: Double) -> [PDFTextLine] {
        (0..<count).map { Self.line("Filler line number \($0) of a page set full to the right edge.", y: y - Double($0) * 12, width: Self.full) }
    }

    /// A quotation's short last line, at its left edge, and a first line indented further
    /// than the rest (as LaTeX's quotation sets it) belong to it.
    @Test func quotationsKeepTheirFirstAndLastLines() throws {
        let intro = Self.line("She read the inscription over the door of the old station house aloud:", x: 65, y: 484, width: Self.full - 15)
        let after = Self.line("Then she closed the door behind her and went down to the harbor.", x: 65, y: 424, width: Self.full - 55)
        let lastLineShort = Self.filler(8, from: 580) + [
            intro,
            Self.line("Here the keepers kept the light for those at sea, and those at", x: 80, y: 472, width: 240),
            Self.line("sea kept faith with the keepers, through every storm and every", x: 80, y: 460, width: 240),
            Self.line("calm that came.", x: 80, y: 448, width: 75),
            Self.line("Then she closed the door behind her and went down to the harbor.", x: 65, y: 436, width: Self.full - 55),
        ]
        var contents = try PDFAnalysis.analyze(pages: [Self.page(lastLineShort)], outline: [])
        var quotation = "Here the keepers kept the light for those at sea, and those at sea kept faith with the keepers, through every storm and every calm that came."
        #expect(contents.paragraphs.suffix(3).map(\.text) == [intro.text, quotation, after.text])
        #expect(contents.paragraphs.suffix(3).map(\.runs) == [
            [], [ChapterContent.StyleRun(range: 0..<quotation.utf16.count, kind: .block(.quote, accent: nil))], [],
        ])

        let firstLineIndented = Self.filler(8, from: 580) + [
            intro,
            Self.line("Here the keepers kept the light for those at sea, and those", x: 90, y: 472, width: 235),
            Self.line("at sea kept faith with the keepers, through every storm and every", x: 75, y: 460, width: 250),
            Self.line("calm, to the last one of all.", x: 75, y: 448, width: 250),
            Self.line("And so it was.", x: 75, y: 436, width: 70),
            after,
        ]
        contents = try PDFAnalysis.analyze(pages: [Self.page(firstLineIndented)], outline: [])
        quotation = "Here the keepers kept the light for those at sea, and those at sea kept faith with the keepers, through every storm and every calm, to the last one of all. And so it was."
        #expect(contents.paragraphs.suffix(3).map(\.text) == [intro.text, quotation, after.text])
        #expect(contents.paragraphs.suffix(2).first?.runs == [ChapterContent.StyleRun(range: 0..<quotation.utf16.count, kind: .block(.quote, accent: nil))])
    }

    /// A list item's lines set in to where its text starts continue it; a bullet starts the
    /// next item even after a full line.
    @Test func listItemsWithHangingIndentsStayWhole() throws {
        let intro = Self.line("The keeper kept three rules, which he wrote out on the first page:", x: 65, y: 484, width: Self.full - 15)
        let lines = Self.filler(8, from: 580) + [
            intro,
            Self.line("• Light the lamp an hour before sunset, whatever the sky may say", y: 472, width: Self.full),
            Self.line("about the weather that is coming in from the sea.", x: 62, y: 460, width: 200),
            Self.line("• Count every ship that passes and write its name in the ledger", y: 448, width: Self.full),
            Self.line("before the ink has had a chance to freeze in the pot by the", x: 62, y: 436, width: 288),
            Self.line("window of the tower.", x: 62, y: 424, width: 100),
            Self.line("2. Keep the ledger dry, and keep it in the tower, where nobody", y: 412, width: Self.full),
            Self.line("else will read it.", x: 64, y: 400, width: 80),
        ]
        let contents = try PDFAnalysis.analyze(pages: [Self.page(lines)], outline: [])
        #expect(contents.paragraphs.suffix(4).map(\.text) == [
            intro.text,
            "• Light the lamp an hour before sunset, whatever the sky may say about the weather that is coming in from the sea.",
            "• Count every ship that passes and write its name in the ledger before the ink has had a chance to freeze in the pot by the window of the tower.",
            "2. Keep the ledger dry, and keep it in the tower, where nobody else will read it.",
        ])
        #expect(contents.paragraphs.allSatisfy { $0.runs.isEmpty })
        #expect(ListMarker.find(in: "(iv) a")?.length == 5 && ListMarker.find(in: "12) b") != nil && ListMarker.find(in: "•") != nil)
        #expect(ListMarker.find(in: "3.5 meters") == nil && ListMarker.find(in: "e.g. this") == nil && ListMarker.find(in: "1990s") == nil)
    }

    /// Paragraphs set large are paragraphs, each its own, with their size kept; a short
    /// large line is a heading.
    @Test func paragraphsSetLargeAreNoHeading() throws {
        let large = PDFTextStyle(size: 14)
        // Enough body text for the body's size to be 10 points.
        var lines = (0..<14).map { Self.line("Body line \($0) of the page, set full to the right edge of the text.", y: 580 - Double($0) * 12, width: Self.full) }
        lines.append(Self.line("A Short Heading", x: 150, y: 400, width: 110, style: large))
        let first = [
            "An introduction set large runs on and on", "over the first lines of the book so that it", "is far longer than any heading would ever",
            "be, which is what makes it a paragraph set", "large rather than a title; it ends here.",
        ]
        let second = [
            "A second paragraph set large starts here,", "and it runs on as long as the first one did", "so that it too is longer than any heading",
            "could be, and it goes on a little further", "before it comes to its end here as well.",
        ]
        var y = 370.0
        for block in [first, second] {
            for (index, text) in block.enumerated() {
                let last = index == block.count - 1
                lines.append(Self.line(text, x: index == 0 ? 70 : 50, y: y, width: last ? 200 : (index == 0 ? Self.full - 20 : Self.full), style: large))
                y -= 17
            }
        }
        let contents = try PDFAnalysis.analyze(pages: [Self.page(lines)], outline: [])
        let paragraphs = contents.paragraphs.suffix(3)
        #expect(paragraphs.map(\.text) == ["A Short Heading", first.joined(separator: " "), second.joined(separator: " ")])
        #expect(paragraphs.map(\.headingSize) == [14, nil, nil])
        #expect(paragraphs.dropFirst().allSatisfy { $0.runs == [ChapterContent.StyleRun(range: 0..<$0.length, kind: .textScale(1.4))] })
    }

    @Test func softHyphensDashesAndLineEnds() throws {
        let lines = [
            Self.line("A soft hyphen marks where a long word like soft\u{00AD}", y: 500, width: Self.full),
            Self.line("ware may break; a dash joins the words around it\u{2014}", y: 488, width: Self.full),
            Self.line("without a space; a spaced dash keeps them apart \u{2013}", y: 476, width: Self.full),
            Self.line("as here; and a path like a/b/", y: 464, width: Self.full),
            Self.line("c stays whole.", y: 452, width: 70),
        ]
        #expect(try Self.paragraphs([Self.page(lines)]) == [
            "A soft hyphen marks where a long word like software may break; a dash joins the words around it\u{2014}without a space; a spaced dash keeps them apart \u{2013} as here; and a path like a/b/c stays whole.",
        ])
    }

    /// A printed line PDFKit hands over in two pieces (a wide gap in it) is one line.
    @Test func piecesOfOnePrintedLineJoin() throws {
        let lines = [
            Self.line("Contents", y: 500, width: 45),
            Self.line("The Harbor", y: 488, width: 50),
            Self.line("7", x: 340, y: 488, width: 5),
            Self.line("The Ledger", y: 476, width: 50),
            Self.line("19", x: 340, y: 476, width: 10),
        ]
        #expect(try Self.paragraphs([Self.page(lines)]) == ["Contents", "The Harbor 7", "The Ledger 19"])
    }

    /// A paragraph runs on over a page break; a line at the top of a page that is indented
    /// starts a new one.
    @Test func paragraphsRunOverPages() throws {
        func filler(_ count: Int, from y: Double) -> [PDFTextLine] {
            (0..<count).map { Self.line("Filler line number \($0) of a page set full to the right edge.", y: y - Double($0) * 12, width: Self.full) }
        }
        let first = Self.page(filler(8, from: 500), index: 0)
        let second = Self.page([Self.line("runs on here.", y: 500, width: 65)] + filler(7, from: 488), index: 1)
        let third = Self.page(
            [Self.line("A new paragraph starts here and runs on as far as the edge.", x: 65, y: 500, width: Self.full - 15)]
                + filler(7, from: 488), index: 2)
        let paragraphs = try Self.paragraphs([first, second, third])
        #expect(paragraphs.count == 3)
        #expect(paragraphs[0].hasSuffix("right edge. runs on here."))
        #expect(paragraphs[2].hasPrefix("A new paragraph starts here and runs on as far as the edge. Filler line number 0"))
    }

    @Test func cjkJoinsWithoutSpacesAcrossPunctuation() throws {
        let style = PDFTextStyle(size: 10)
        func line(_ text: String, x: Double = 50, y: Double, width: Double = 300) -> PDFTextLine {
            PDFTextLine(text: text, box: PDFBox(x: x, y: y, width: width, height: 13), spans: [PDFTextSpan(range: 0..<text.utf16.count, style: style)])
        }
        let lines = [
            line("他看了看窗外，雨还在下。他说：“我们再等一", x: 70, y: 500, width: 280),
            line("等吧。”她点点头，拿起了手边的iPhone", y: 487),
            line("和一本旧书。", y: 474, width: 60),
            line("天黑了。", x: 70, y: 461, width: 40),
        ]
        let paragraphs = try Self.paragraphs([Self.page(lines)])
        #expect(paragraphs == ["他看了看窗外，雨还在下。他说：“我们再等一等吧。”她点点头，拿起了手边的iPhone和一本旧书。", "天黑了。"])
    }

    // MARK: Running heads and page numbers

    @Test func pageNumbersInTheirManyForms() throws {
        for number in ["12", "- 12 -", "— 7 —", "xii", "IV", "[3]", "第 12 页", "第十二页", "第3页 共9页", "3 / 9", "Page 4", "page 4 of 9", "１２"] {
            #expect(PageNumberPattern.matches(number), "\(number)")
        }
        for text in ["I", "Chapter 12", "mild", "dim", "mix", "The End", "12 Angry Men", "第十二章", "civil", "MMXXVI"] where text != "I" {
            #expect(!PageNumberPattern.matches(text), "\(text)")
        }
        #expect(PageNumberPattern.matches("I"))
        #expect(PageFurniture.mask("XII  The Title 34") == "# the title #")
    }

    @Test func repeatedScannedProseWithShorterGlyphBoundsSurvives() {
        let pages = (0..<8).map { index in
            PDFPageText(index: index, width: 400, height: 600, lines: [
                Self.line("On the morning of day \(index) the harbor", y: 535, width: Self.full, style: PDFTextStyle(size: 8)),
                Self.line("was still and the water was clear.", y: 523, width: Self.full),
                Self.line("Page \(index + 1) of 8", y: 16, width: 60)
            ], recognized: true)
        }
        let dropped = PageFurniture.furniture(in: pages, bodySize: 10)
        for lines in dropped { #expect(lines == [2]) }
    }

    @Test func runningHeadsRepeatChapterHeadingsDoNot() throws {
        func page(_ index: Int, head: String?, foot: String?, first: String = "Body text of the page set full to the right edge.") -> PDFPageText {
            var lines: [PDFTextLine] = []
            if let head { lines.append(Self.line(head, x: 150, y: 570, width: 100, style: PDFTextStyle(size: 8))) }
            lines.append(Self.line("\(first) \(index)", y: 540, width: Self.full, style: first.hasPrefix("Chapter") ? PDFTextStyle(size: 16) : Self.body))
            for row in 1..<20 { lines.append(Self.line("Body text line \(row) of the page set full to the right edge.", y: 540 - Double(row) * 12, width: Self.full)) }
            if let foot { lines.append(Self.line(foot, x: 195, y: 30, width: 10, style: PDFTextStyle(size: 8))) }
            return PDFPageText(index: index, width: 400, height: 600, lines: lines)
        }
        let pages = (0..<8).map { index in
            page(
                index, head: index == 0 || index == 4 ? nil : (index % 2 == 0 ? "THE BOOK \(index + 1)" : "Chapter Title"),
                foot: index == 0 ? nil : "\(index + 1)",
                first: index == 0 || index == 4 ? "Chapter \(index / 4 + 1)" : "Body text of the page set full to the right edge.")
        }
        let dropped = PageFurniture.furniture(in: pages, bodySize: 10)
        for (index, page) in pages.enumerated() {
            let kept = page.lines.enumerated().filter { !dropped[index].contains($0.offset) }.map(\.element.text)
            #expect(!kept.contains { $0.hasPrefix("THE BOOK") || $0 == "Chapter Title" || $0 == "\(index + 1)" }, "page \(index)")
            if index == 0 || index == 4 { #expect(kept.first == "Chapter \(index / 4 + 1) \(index)") }
            #expect(kept.count == 20)
        }
    }

    /// Lines in the body's size inside the text block stay, however they repeat: first
    /// lines standing apart above a blank line (paragraphs set in blocks), a numeral opening
    /// a section. Running heads in the body's size outside it go, alternating or not.
    @Test func linesInsideTheTextBlockAreNoRunningHeads() throws {
        let titles = ["The Harbor", "The Ledger", "The Storm", "The Lamp", "The Gulls", "The Fog", "The Orchard", "The Spring"]
        let pages = (0..<16).map { index -> PDFPageText in
            var lines: [PDFTextLine] = []
            let opensSection = index == 6
            if !opensSection {
                lines.append(Self.line(index % 2 == 0 ? "THE BOOK" : titles[index / 2], x: 170, y: 570, width: 60))
            }
            var y = 540.0
            if opensSection {
                lines.append(Self.line("IV", x: 195, y: y, width: 10))
                y -= 24
            } else if index % 3 == 0 {
                // A paragraph's last line, then a blank line.
                lines.append(Self.line("and so the paragraph ends here.", y: y, width: 150))
                y -= 24
            }
            // Text that differs from page to page, as a book's does.
            let words = SampleText.english[index % SampleText.english.count].split(separator: " ")
            var row = index
            while y >= 96 {
                let start = (row * 7) % max(words.count - 10, 1)
                lines.append(Self.line(words[start..<start + 10].joined(separator: " "), y: y, width: Self.full))
                row += 1
                y -= 12
            }
            lines.append(Self.line("\(index + 1)", x: 197, y: 30, width: 6))
            return PDFPageText(index: index, width: 400, height: 600, lines: lines)
        }
        let dropped = PageFurniture.furniture(in: pages, bodySize: 10)
        for (index, page) in pages.enumerated() {
            let gone = page.lines.enumerated().filter { dropped[index].contains($0.offset) }.map(\.element.text)
            let expected = index == 6 ? ["7"] : [index % 2 == 0 ? "THE BOOK" : titles[index / 2], "\(index + 1)"]
            #expect(gone == expected, "page \(index)")
        }
    }

    // MARK: Styles and words

    static func fontStyle(_ name: String) -> [Bool] {
        let style = FontNameStyle(postScriptName: name)
        return [style.isBold, style.isItalic]
    }

    @Test func fontNamesSpellBoldAndItalic() throws {
        #expect(Self.fontStyle("ABCDEF+MinionPro-BoldIt") == [true, true])
        #expect(Self.fontStyle("TimesNewRomanPS-ItalicMT") == [false, true])
        #expect(Self.fontStyle("Arial,Bold") == [true, false])
        #expect(Self.fontStyle("Helvetica-Light") == [false, false])
        #expect(Self.fontStyle("Boldface") == [false, false])
        #expect(TextShift.classify(baselineOffset: 3, size: 7) == .superscript)
        #expect(TextShift.classify(baselineOffset: -2, size: 7) == .subscript)
        #expect(TextShift.classify(baselineOffset: 0.5, size: 10) == .none)
    }

    @Test func hyphensStayInCompoundsTheBookWrites() throws {
        let vocabulary = try Dehyphenator.vocabulary(of: ["An e-mail came, and a well-", "known one; the keeper read it."])
        #expect(vocabulary.compounds == ["e-mail"])
        #expect(!vocabulary.words.contains("well") && !vocabulary.words.contains("known"))
        let dehyphenator = Dehyphenator(bookWords: vocabulary.words, bookCompounds: vocabulary.compounds) { ["well", "known", "keeper", "something", "email"].contains($0) }
        #expect(!dehyphenator.joins("e", "mail"))
        #expect(!dehyphenator.joins("well", "known"))
        #expect(dehyphenator.joins("some", "thing"))
        #expect(dehyphenator.joins("keep", "er"))
        #expect(dehyphenator.joins("uncharacteristi", "cally"))
    }

    @Test func bodyColorsAndGrays() throws {
        let blue = ReaderColor(red: 0.1, green: 0.2, blue: 0.7)
        let profile = BodyProfile(size: 10, color: blue)
        #expect(profile.distinctColor(ReaderColor(red: 0.12, green: 0.2, blue: 0.69)) == nil)
        #expect(profile.distinctColor(ReaderColor(red: 0.3, green: 0.3, blue: 0.3)) == nil)
        #expect(profile.distinctColor(ReaderColor(red: 0.8, green: 0.1, blue: 0.1)) != nil)
        #expect(CJK.isWide("中") && CJK.isWide("。") && CJK.isWide("ア") && !CJK.isWide("한") && !CJK.isWide("a"))
    }

    // MARK: Outline targets

    /// A bookmark points at the first line at or below its target; one past the last
    /// line of its page points at the next page's first.
    @Test func bookmarksFindTheirLines() throws {
        func filler(_ count: Int, from y: Double, label: String) -> [PDFTextLine] {
            (0..<count).map { Self.line("\(label) line \($0) of a page set full to the right edge of it.", y: y - Double($0) * 12, width: Self.full) }
        }
        let heading = PDFTextLine(
            text: "The Ledger", box: PDFBox(x: 150, y: 400, width: 100, height: 16),
            spans: [PDFTextSpan(range: 0..<10, style: PDFTextStyle(size: 16, isBold: true))])
        let first = Self.page(filler(8, from: 520, label: "Alpha") + [heading] + filler(5, from: 380, label: "Beta"), index: 0)
        let second = Self.page(filler(10, from: 520, label: "Gamma"), index: 1)
        let outline = [
            OutlineEntry(title: "Opening", depth: 0, page: 0),
            OutlineEntry(title: "The Ledger", depth: 1, page: 0, top: 420),
            OutlineEntry(title: "Next", depth: 0, page: 0, top: 50),
        ]
        let contents = try PDFAnalysis.analyze(pages: [first, second], outline: outline)
        #expect(contents.chapters.map(\.title) == ["Opening", "Next"])
        #expect(contents.toc.map(\.chapterIndex) == [0, 0, 1])
        let opening = (try? contents.chapter(at: 0).text) ?? ""
        let ledger = contents.toc[1].utf16Offset
        #expect((opening as NSString).substring(from: ledger).hasPrefix("The Ledger\nBeta line 0"))
        let next = (try? contents.chapter(at: 1).text) ?? ""
        #expect(next.hasPrefix("Gamma line 0"))
    }

    /// On a page of two columns, a bookmark into the right column points at its line
    /// there, not at the left column's line at the same height.
    @Test func bookmarksFindTheirColumn() throws {
        var lines: [PDFTextLine] = []
        for row in 0..<20 { lines.append(Self.line("Left column row \(row) of the page set full to the edge.", x: 40, y: 560 - Double(row) * 12, width: 230)) }
        for row in 0..<8 { lines.append(Self.line("Right column row \(row) of the page set full to the edge.", x: 300, y: 560 - Double(row) * 12, width: 230)) }
        lines.append(PDFTextLine(
            text: "The Ledger", box: PDFBox(x: 360, y: 450, width: 100, height: 16),
            spans: [PDFTextSpan(range: 0..<10, style: PDFTextStyle(size: 16, isBold: true))]))
        for row in 8..<18 { lines.append(Self.line("Right column row \(row) of the page set full to the edge.", x: 300, y: 560 - Double(row + 2) * 12, width: 230)) }
        let page = PDFPageText(index: 0, width: 570, height: 600, lines: lines)
        let outline = [OutlineEntry(title: "Opening", depth: 0, page: 0), OutlineEntry(title: "The Ledger", depth: 0, page: 0, top: 470, left: 300)]
        let contents = try PDFAnalysis.analyze(pages: [page], outline: outline)
        #expect(contents.chapters.map(\.title) == ["Opening", "The Ledger"])
        #expect(try contents.chapter(at: 0).text.hasSuffix("Right column row 7 of the page set full to the edge."))
        #expect(try contents.chapter(at: 1).text.hasPrefix("The Ledger\nRight column row 8"))
    }

    /// Joining stops when the task is canceled, as reading the pages does.
    @Test func joiningStopsWhenCanceled() async throws {
        let pages = [Self.page(Self.filler(8, from: 500))]
        let analysis = await Task { () -> Result<PDFContents, any Error> in
            withUnsafeCurrentTask { $0?.cancel() }
            return Result { try PDFAnalysis.analyze(pages: pages, outline: []) }
        }.value
        #expect(throws: CancellationError.self) { try analysis.get() }
        let vocabulary = await Task { () -> Result<Int, any Error> in
            withUnsafeCurrentTask { $0?.cancel() }
            return Result { try Dehyphenator.vocabulary(of: ["one line"]).words.count }
        }.value
        #expect(throws: CancellationError.self) { try vocabulary.get() }
    }
}

extension RuleTests {
    @Test func bookTitleWithVariableGlyphBoundsDoesNotInterruptPageTurn() throws {
        var pages: [PDFPageText] = []
        for i in 0..<7 {
            var lines: [PDFTextLine] = []
            if i == 2 {
                lines = [Self.line("A History", y: 538, width: 50), Self.line("of Rivers", x: 108, y: 538)]
            } else if i.isMultiple(of: 2) {
                lines = [Self.line("A History of Rivers", y: 538, style: .init(size: i == 4 ? 14 : 10))]
            }
            lines.append(Self.line(i == 4 ? "们还会受到影响。" : "Opening line \(i)", y: i == 4 ? 519 : 508,
                                   width: i == 4 ? 90 : Self.full))
            lines.append(Self.line(i == 3 ? "人" : "End \(i)", y: 490, width: Self.full))
            var page = Self.page(lines, index: i)
            page.recognized = true
            pages.append(page)
        }
        try PDFOCRReader.normalizeBody(in: &pages)
        let text = try Self.paragraphs(pages).joined(separator: "\n")
        #expect(!text.contains("History"))
        #expect(!text.contains("Rivers"))
        #expect(text.contains("人们还会受到影响。"))
    }

    @Test func repeatedProseAndAnIdenticalLineInsideTheTextBlockSurvive() {
        let pages = (0..<7).map { i in
            PDFPageText(index: i, width: 400, height: 600, lines: [
                Self.line("A History of Rivers", y: 540, width: i == 3 ? Self.full : 100),
                Self.line("The river flooded.", y: i == 3 ? 523 : (i == 4 ? 528 : 510), width: Self.full),
                Self.line("A History of Rivers", y: 480)
            ], recognized: true)
        }
        let dropped = PageFurniture.furniture(in: pages, bodySize: 10)
        #expect(dropped[3].isEmpty)
        #expect(dropped[4].isEmpty)
        #expect(dropped.allSatisfy { !$0.contains(2) })
    }
}

extension RuleTests {
    @Test func shiftedChapterAndShortAppendixUseNearbyRunningHeads() {
        var pages: [PDFPageText] = []
        for i in 0...9 {
            let opening = i == 0 || i == 7
            let title = i == 7 ? "附录 B 访谈记录" : i == 9 ? "附录B 访谈记录" : "Chapter 8 Rivers"
            var lines = [Self.line(title, x: opening ? 150 : 250, y: opening ? 450 : i == 5 ? 514 : 540, width: 100)]
            if i == 3 { lines.insert(Self.line("23", y: 575), at: 0) }
            if i > 0 && i.isMultiple(of: 2) { lines = [] }
            lines.append(Self.line("Text on page \(i)", y: opening ? 405 : 480))
            lines.append(Self.line("Next paragraph.", y: opening ? 390 : 468))
            pages.append(PDFPageText(index: i, width: 400, height: 600, lines: lines, recognized: true))
        }
        let dropped = PageFurniture.furniture(in: pages, bodySize: 10)
        #expect(dropped[0].isEmpty && dropped[7].isEmpty)
        #expect(dropped[3] == [0, 1])
        #expect(dropped[5] == [0])
        #expect(dropped[9] == [0])
    }
}
