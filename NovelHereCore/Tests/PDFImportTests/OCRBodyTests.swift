import Foundation
import Testing
import Vision
@testable import PDFImport

@Suite struct OCRBodyTests {
    @Test func languageChoicesFollowTheAccurateRequest() throws {
        let request = VNRecognizeTextRequest()
        request.revision = VNRecognizeTextRequestRevision3
        request.recognitionLevel = .accurate
        let actual = try PDFOCRSettings.supportedLanguages()
        #expect(!actual.isEmpty)
        #expect(try actual == request.supportedRecognitionLanguages())
    }

    @Test func glyphHeightsCannotCreateAHeadingOrResizeASentence() throws {
        var scan = RuleTests.page([
            RuleTests.line("A light flickered in the tower. Someone", y: 505, width: 300),
            RuleTests.line("had left the lantern burning all night.", y: 492, width: 300, style: .init(size: 14)),
            RuleTests.line("She ran up the worn stone steps and", y: 479, width: 300, style: .init(size: 8)),
            RuleTests.line("opened the blue door.", y: 466)
        ])
        scan.recognized = true
        var pages = [scan]
        try PDFOCRReader.normalizeBody(in: &pages)
        #expect(pages[0].lines.map(\.box) == scan.lines.map(\.box))
        let chapter = try PDFAnalysis.analyze(pages: pages, outline: []).chapter(at: 0)
        #expect(chapter.styleRuns.isEmpty)
        #expect(chapter.text.contains("Someone had left the lantern burning all night."))
        let native = RuleTests.page([RuleTests.line("Real formatting", y: 500, style: .init(size: 11, isBold: true))])
        pages = [native, scan]
        try PDFOCRReader.normalizeBody(in: &pages)
        #expect(pages[0] == native)
        #expect(pages[1].lines.allSatisfy { $0.size == 11 })
    }
}
