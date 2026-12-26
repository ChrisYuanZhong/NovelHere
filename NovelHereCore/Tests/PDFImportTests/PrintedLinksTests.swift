import CoreModel
import Foundation
import Testing
@testable import PDFImport

struct PrintedLinksTests {
    @Test func legacyChaptersKeepOffsetsWithMergedRowsAndWrongPageNumbers() throws {
        var stored = StoredPDFContents()
        stored.append("目录\n第3章 数据洽埋43\n3.1 引言43 3.1.1 业务驱动因素45 3.1.2 目标和原则46\n3.2 活动999\n3.2.1 规划组织数据治理53\n3.2.2\n新的方法54")
        let a = "前言📘。\n第3章 数据治理\n3.1 引言\n正文。\n3.1.1业务驱动因素\n第3章数据治理\n3.1.2 目标和原则"
        let b = "前面提到3.2 活动。\n3.2：活动\n3.2.1 规划组织钓数据治理\n第3章 数据治理\n3.2.2新的方法"
        stored.append(a)
        stored.append(b)
        let entries = try stored.detected(onlyLinked: true)
        #expect(entries.map(\.level) == [0, 0, 1, 2, 2, 1, 2, 2])
        #expect(entries.map(\.chapterIndex) == [0, 1, 1, 1, 1, 2, 2, 2])
        #expect(entries.first?.title == "目录")
        for entry in entries.dropFirst() {
            let text = entry.chapterIndex == 1 ? a : b
            #expect((text as NSString).substring(from: entry.utf16Offset).hasPrefix(entry.title))
        }
    }

    @Test func wholeRowsOnlyAndOrderBeatsEarlierMentions() throws {
        var stored = StoredPDFContents()
        stored.append("Table des matières\nLe départ ... 5\nLes étoiles ... 15\nRetour au port ... 34")
        let text = "Les étoiles\nLe départ\nNous regardons les étoiles dans le ciel.\nLes étoiles\nRetour au\nport"
        stored.append(text)
        let entries = try stored.detected(onlyLinked: true)
        #expect(entries.map(\.title) == ["Table des matières", "Le départ", "Les étoiles", "Retour au port"])
        #expect(entries.dropFirst(2).first?.utf16Offset == (text as NSString).range(of: "Les étoiles", options: .backwards).location)
        #expect(entries.last?.utf16Offset == (text as NSString).range(of: "Retour au").location)
    }

    @Test func pageConsensusAndNumberConflicts() throws {
        let rows = ["Contents", "1 Sunrise ... 5", "1.1 Landing ... 6", "1.2 Departure ... 7", "1.3 New city ... 999",
                    "1 Sunrise", "1.1 Landing", "1.1 Landing", "1.2 Departure", "1.8 New city", "1.3 New city"]
        let pages = [0, 0, 0, 0, 0, 10, 10, 11, 12, 13, 14]
        let links = try PrintedLinks.resolve(rows.indices.map { .init(text: rows[$0], index: $0, page: pages[$0]) })
        #expect(links[7] == .heading("1.1 Landing", 1))
        #expect(links[9] == nil)
        #expect(links[10] == .heading("1.3 New city", 1))
    }

    @Test func indentationOnUnnumberedListAndSplitVisionObservations() throws {
        var list = RuleTests.page([
            RuleTests.line("Inhalt", y: 480),
            RuleTests.line("Am Meer", y: 450), RuleTests.line("12", x: 290, y: 450),
            RuleTests.line("Das Schiff", x: 90, y: 430), RuleTests.line("13", x: 290, y: 430),
            RuleTests.line("Die Reise", y: 410), RuleTests.line("14", x: 290, y: 410)
        ])
        var body = RuleTests.page(["Am Meer", "Ein erster Satz.", "Das Schiff", "Noch ein Satz.", "Die Reise", "Ende."].enumerated().map {
            RuleTests.line($0.element, y: 480 - 20 * Double($0.offset))
        }, index: 1)
        list.recognized = true
        body.recognized = true
        let result = try PDFAnalysis.analyze(pages: [list, body], outline: [])
        #expect(result.toc.map(\.title) == ["Inhalt", "Am Meer", "Das Schiff", "Die Reise"])
        #expect(result.toc.map(\.level) == [0, 0, 1, 0])
    }

    @Test func laterStoragePartsKeepTheirSubsections() throws {
        let body = String(repeating: "0123456789abcdef ", count: 1400)
        let text = "Contents\nChapter 7 Birds ... 1\n7.1 Flight ... 2\n7.2 Wings ... 8\nChapter 7 Birds\n7.1 Flight\n" + body + "\n7.2 Wings"
        let entries = PDFBook.detectedEntries(in: text, chapterIndex: 4)
        #expect(entries.map(\.level) == [0, 0, 1, 1])
        #expect(entries.last?.utf16Offset == text.utf16.count - "7.2 Wings".utf16.count)
    }

    @Test func unusableListFallsBackAndShortTitlesDoNotFuzzyMatch() throws {
        var stored = StoredPDFContents()
        stored.append("目录\n3.1 引言 ... 5\n3.2 方法 ... 7\n3.3 结果 ... 9")
        stored.append("Chapter 1\n3.1 引用\n3.2 办法\n正文参见 3.3 结果。")
        #expect(try stored.detected(onlyLinked: true).isEmpty)
        #expect(try stored.detected().map(\.title) == ["目录", "Chapter 1"])
    }
}

extension PrintedLinksTests {
    @Test func recognizesArabicDigitsAndNumberedParentsWithoutSubtitles() throws {
        var stored = StoredPDFContents()
        stored.append("المحتويات\n١ البداية .... ٥\n١.١ المقدمة .... ٦\n٢ النهاية .... ٨")
        stored.append("1 البداية\nصباح الخير.\n1.1 المقدمة\nالسماء صافية.\n2 النهاية")
        #expect(try stored.detected(onlyLinked: true).map(\.level) == [0, 0, 1, 0])
        var english = StoredPDFContents()
        english.append("Contents\nChapter 1 .... 12\n1.1 First section .... 13\nChapter 2 .... 17")
        english.append("Chapter 1\n1.1 First section\nHere we go.\nChapter 2")
        #expect(try english.detected(onlyLinked: true).map(\.level) == [0, 0, 1, 0])
    }

    @Test func repeatedMarginLabelIsRemovedButAnInlineMentionRemains() throws {
        var pages = [
            RuleTests.page([RuleTests.line("Contents", y: 480), RuleTests.line("Chapter 1 Snow ... 1", y: 430),
                            RuleTests.line("1.1 Mountains ... 2", y: 400)]),
            RuleTests.page([RuleTests.line("Chapter 1 Snow", y: 430), RuleTests.line("1.1 Mountains", y: 360),
                            RuleTests.line("Chapter 1 Snow was our favorite.", y: 330)], index: 1)
        ]
        for i in 2...5 {
            pages.append(RuleTests.page([RuleTests.line("Chapter 1 Snow", y: 550),
                                         RuleTests.line("We counted \(i) snowflakes.", y: 533)], index: i))
        }
        for i in pages.indices { pages[i].recognized = true }
        let links = try PrintedLinks.analyze(&pages)
        #expect(links[3] == .heading("Chapter 1 Snow", 0))
        #expect(pages[1].lines.last?.text == "Chapter 1 Snow was our favorite.")
        #expect(pages.dropFirst(2).allSatisfy { $0.lines.count == 1 })
    }
}
