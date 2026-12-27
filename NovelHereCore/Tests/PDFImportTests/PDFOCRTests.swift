import CoreGraphics
import CoreModel
import Foundation
import ImageIO
import PDFKit
import Testing
@testable import PDFImport

@Suite struct PDFOCRTests {
    private func withDirectory<T>(_ body: (URL) throws -> T) throws -> T {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("nh-ocr-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        return try body(directory)
    }

    /// A true image-only page: the original PDF's CoreText glyphs are rasterized before
    /// embedding, so successful extraction must come from Vision rather than PDFKit.
    private func scan() throws -> Data {
        let writer = try PDFWriter()
        writer.beginPage()
        writer.draw("The quiet garden is full of flowers.", x: 25, y: 480, size: 22)
        writer.draw("We read a story beside the window.", x: 25, y: 445, size: 22)
        let original = try #require(PDFDocument(data: writer.finish()))
        let page = try #require(original.page(at: 0)?.pageRef)
        let png = try #require(CoverRenderer.png(of: page, maxPixels: 1_800))
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 420, height: 600)
        let consumer = try #require(CGDataConsumer(data: data))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.draw(image, in: box)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    @Test func nativeTextIsPreservedAndCheckpointsKeepFormatting() throws {
        try withDirectory { directory in
            try PDFFixtures.withFile(PDFBookTests.simpleBook()) { url in
                let settings = PDFOCRSettings(directory: directory, language: "en-US", progress: { _, _ in })
                let plain = try PDFBook(url: url)
                let recognized = try PDFBook(url: url, ocr: settings)
                #expect(try recognized.chapter(at: 0) == plain.chapter(at: 0))
                let repeated = try PDFBook(url: url, ocr: settings)
                #expect(try repeated.chapter(at: 0) == recognized.chapter(at: 0))
                #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("ocr-page-0.json").path))
            }
        }
    }

    @Test(.timeLimit(.minutes(2))) func imageOnlyPageIsRecognizedOnCPUAndPreviewIsReused() throws {
        try withDirectory { directory in
            try PDFFixtures.withFile(scan()) { url in
                #expect(try PDFBook(url: url).textlessPageRatio == 1)
                let settings = PDFOCRSettings(directory: directory, language: "en-US", progress: { _, _ in })
                let preview = try PDFBook.preview(url: url, ocr: settings, pageIndex: 0)
                #expect(preview.text.contains("quiet garden"))
                #expect(preview.pageIndex == 0 && preview.pageCount == 1)
                let image = try #require(CGImageSourceCreateWithData(preview.image as CFData, nil))
                let properties = try #require(CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any])
                let width = try #require(properties[kCGImagePropertyPixelWidth] as? Int)
                let height = try #require(properties[kCGImagePropertyPixelHeight] as? Int)
                #expect(max(width, height) == PDFOCRSettings.maxRenderPixels)
                let pageURL = directory.appendingPathComponent("ocr-page-0.json")
                let before = try Data(contentsOf: pageURL)
                let book = try PDFBook(url: url, ocr: settings)
                #expect(try book.chapter(at: 0).text.contains("quiet garden"))
                #expect(try Data(contentsOf: pageURL) == before)
            }
        }
    }

    @Test func rotatedPreviewUsesDisplayCoordinatesAndPageNumbersDoNotSuppressOCR() throws {
        let nativeData = try PDFBookTests.simpleBook()
        let source = try #require(PDFDocument(data: nativeData))
        let page = try #require(source.page(at: 0))
        page.rotation = 90
        let data = try #require(source.dataRepresentation())
        try withDirectory { directory in
            try PDFFixtures.withFile(data) { url in
                let preview = try PDFBook.preview(url: url, ocr: PDFOCRSettings(directory: directory, language: nil, progress: { _, _ in }))
                let imageSource = try #require(CGImageSourceCreateWithData(preview.image as CFData, nil))
                let image = try #require(CGImageSourceCreateImageAtIndex(imageSource, 0, nil))
                #expect(image.width > image.height)
                let checkpoint = try PDFOCRCheckpoint(settings: PDFOCRSettings(directory: directory, language: nil, progress: { _, _ in }), pageCount: 1)
                let loaded = try checkpoint.page(at: 0)
                let saved = try #require(loaded)
                #expect(saved.width > saved.height)
            }
        }
        let box = PDFBox(x: 0, y: 0, width: 20, height: 10)
        let number = PDFPageText(index: 0, width: 420, height: 600, lines: [PDFTextLine(text: "123", box: box, spans: [])])
        #expect(!PDFOCRReader.hasUsableText(number))
    }

    @Test func checkpointConfigurationCannotBeMixedAndStorageErrorsAreEager() throws {
        try withDirectory { directory in
            try PDFFixtures.withFile(PDFBookTests.simpleBook()) { url in
                let settings = PDFOCRSettings(directory: directory, language: "en-US", progress: { _, _ in })
                _ = try PDFBook(url: url, ocr: settings)
                let other = PDFOCRSettings(directory: directory, language: "zh-Hans", progress: { _, _ in })
                #expect(throws: PDFOCRError.storage) { _ = try PDFBook(url: url, ocr: other) }
                try Data("broken".utf8).write(to: directory.appendingPathComponent("ocr-page-0.json"))
                let repaired = try PDFBook(url: url, ocr: settings)
                #expect(try repaired.chapter(at: 0) == PDFBook(url: url).chapter(at: 0))
                #expect(throws: PDFOCRError.page(4)) { _ = try PDFBook.preview(url: url, ocr: settings, pageIndex: 4) }
            }
        }
    }

    @Test(arguments: [true, false]) func canceledImportRetainsCompletedPagesForResume(asyncImport: Bool) async throws {
        let writer = try PDFWriter()
        for _ in 0..<3 {
            writer.beginPage()
            writer.draw("A page of native text remains intact.", x: 30, y: 450)
        }
        let data = writer.finish()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("nh-ocr-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try await PDFFixtures.withFile(data) { url in
            let settings = PDFOCRSettings(directory: directory, language: nil, progress: { completed, _ in
                if completed == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            })
            let canceled = await Task { () -> Result<PDFBook, Error> in
                do {
                    if asyncImport { return .success(try await PDFBook.recognizing(url: url, ocr: settings)) }
                    return .success(try PDFBook(url: url, ocr: settings))
                } catch { return .failure(error) }
            }.value
            #expect(throws: CancellationError.self) { _ = try canceled.get() }
            #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("ocr-page-0.json").path))
            #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("ocr-page-1.json").path))
            let resumed = try PDFBook(url: url, ocr: PDFOCRSettings(directory: directory, language: nil, progress: { _, _ in }))
            #expect(resumed.textlessPageRatio == 0)
        }
    }
}
