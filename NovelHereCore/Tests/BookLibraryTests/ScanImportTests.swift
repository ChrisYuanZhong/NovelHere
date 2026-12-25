import CoreModel
import ListeningContracts
import PDFImport
import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import BookLibrary

@Suite struct ScanImportTests {
    @Test func structuralHeadingsDoNotNeedAFormattingSwitchButNativeStylesDo() {
        let heading = ChapterContent.StyleRun(range: 0..<5, kind: .heading(level: 1))
        #expect(!BookLibrary.hasOptionalFormatting([heading]))
        #expect(BookLibrary.hasOptionalFormatting([heading, .init(range: 6..<9, kind: .bold)]))
    }

    @Test func onlyConfirmedJobsSurviveAndChangedSourcesCannotReusePages() async throws {
        let fixture = try LibraryFixture()
        let url = try fixture.write(SimplePDF.pictures(pageCount: 2), named: "book.pdf")
        let root = url.deletingLastPathComponent().appendingPathComponent("pending")
        let abandoned = try await ScanImport.prepare(from: url, in: root)
        let saved = try await ScanImport.prepare(from: url, in: root).confirmed(language: "zh-Hans")
        let jobs = ScanImport.recover(in: root)
        #expect(jobs.map(\.id) == [saved.id])
        #expect(!FileManager.default.fileExists(atPath: abandoned.source.path))
        let job = try #require(jobs.first)
        try SimplePDF.pictures(pageCount: 1).write(to: job.source)
        await #expect(throws: BookImportFailure.corrupt) {
            try await fixture.library.importBook(from: job.source, options: job.options)
        }
        await job.discard()
        #expect(ScanImport.recover(in: root).isEmpty)
    }

    @Test func emptyRecognitionDoesNotPublishAndCancellationRevokesRestart() async throws {
        let fixture = try LibraryFixture()
        let url = try fixture.write(SimplePDF.pictures(pageCount: 1), named: "blank.pdf")
        let root = url.deletingLastPathComponent().appendingPathComponent("pending")
        let job = try await ScanImport.prepare(from: url, in: root).confirmed(language: nil)
        await #expect(throws: BookImportFailure.noText) {
            try await fixture.library.importBook(from: job.source, options: job.options)
        }
        job.forgetConfirmation()
        #expect(ScanImport.recover(in: root).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: job.source.path))
    }

    private func lanternImage() throws -> CGImage {
        let bitmap = try #require(CGContext(
            data: nil, width: 1260, height: 1800, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        bitmap.setFillColor(CGColor(gray: 1, alpha: 1))
        bitmap.fill(CGRect(x: 0, y: 0, width: 1260, height: 1800))
        let line = NSAttributedString(string: "The lantern lit the winding path.", attributes: [
            .init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 58, nil)])
        bitmap.textPosition = CGPoint(x: 110, y: 1000)
        CTLineDraw(CTLineCreateWithAttributedString(line), bitmap)
        return try #require(bitmap.makeImage())
    }

    @Test func mixedPDFPreviewsTheScanAndKeepsNativeTextWithEitherChoice() async throws {
        let image = try lanternImage()
        let pdf = try SimplePDF.document(pageCount: 5) { context, index in
            switch index {
            case 3: context.draw(image, in: CGRect(x: 0, y: 0, width: 420, height: 600))
            case 4: break // A blank page should contribute nothing.
            default:
                let text = NSAttributedString(string: "Native passage number \(index) stays intact.", attributes: [
                    .init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 14, nil)])
                context.textPosition = CGPoint(x: 50, y: 400)
                CTLineDraw(CTLineCreateWithAttributedString(text), context)
            }
        }
        for nativeOnly in [false, true] {
            let fixture = try LibraryFixture()
            let url = try fixture.write(pdf, named: "Mixed.pdf")
            let pages = IndexSet([3, 4])
            await #expect(throws: BookImportFailure.scannedPDF(pages: pages)) {
                try await fixture.library.importBook(from: url)
            }
            let root = fixture.root.appendingPathComponent("pending")
            let draft = try await ScanImport.prepare(from: url, in: root, textlessPages: pages)
            #expect(draft.hasNativeText)
            let preview = try draft.preview(language: "en-US", pageIndex: nil)
            #expect(preview.pageIndex == 3)
            #expect(preview.text.contains("lantern"))
            #expect(try draft.preview(language: "en-US", pageIndex: 4).text.isEmpty)
            _ = try draft.confirmed(language: "en-US", nativeOnly: nativeOnly)
            let job = try #require(ScanImport.recover(in: root).first)
            let book = try await fixture.library.importBook(from: job.source, options: job.options).book
            #expect(fixture.library.usedRecognition(for: book) == !nativeOnly)
            var text = ""
            for index in 0..<book.chapterCount {
                text += try await fixture.library.storedContent(bookID: book.id, index: index).text
            }
            for i in 0..<3 {
                #expect(text.components(separatedBy: "Native passage number \(i) stays intact.").count == 2)
            }
            #expect(text.contains("lantern") == !nativeOnly)
            await job.discard()
        }
    }

    @Test func imageOnlyImportSurvivesRelaunchWithoutTheOriginalOrCheckpoints() async throws {
        let image = try lanternImage()
        let pdf = try SimplePDF.document(pageCount: 1) { context, _ in
            context.draw(image, in: CGRect(x: 0, y: 0, width: 420, height: 600))
            // A native footer must not hide a raster body.
            let footer = NSAttributedString(string: "Page 1 of 9", attributes: [
                .init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 10, nil)])
            context.textPosition = CGPoint(x: 185, y: 15)
            CTLineDraw(CTLineCreateWithAttributedString(footer), context)
        }
        let fixture = try LibraryFixture()
        let url = try fixture.write(pdf, named: "Lantern.pdf")
        await #expect(throws: BookImportFailure.scannedPDF(pages: IndexSet(integersIn: 0..<1))) { try await fixture.library.importBook(from: url) }
        let root = url.deletingLastPathComponent().appendingPathComponent("pending")
        let draft = try await ScanImport.prepare(from: url, in: root, textlessPages: IndexSet(integer: 0))
        try FileManager.default.removeItem(at: url)
        let preview = try draft.preview(language: "en-US", pageIndex: nil)
        #expect(preview.text.contains("lantern"))
        _ = try draft.confirmed(language: "en-US")
        let job = try #require(ScanImport.recover(in: root).first)
        let result = try await fixture.library.importBook(from: job.source, options: job.options)
        await job.discard()
        let library = fixture.relaunched()
        let book = result.book
        #expect(book.metadata.title == "Lantern")
        #expect(library.usedRecognition(for: book))
        #expect(await !library.offersBookFormatting(for: book))
        let marker = BookFiles.recognitionMarker(in: try #require(library.sourceFileURL(of: book)).deletingLastPathComponent())
        try Data("Vision OCR".utf8).write(to: marker)
        #expect(await !library.offersBookFormatting(for: book))
        let original = try #require(library.sourceFileURL(of: book))
        #expect(try Data(contentsOf: original) == pdf)
        #expect(try await library.displayChapter(bookID: book.id, index: 0).text.contains("winding path"))
        _ = try await library.chapter(bookID: book.id, index: 0)
        #expect(try await library.importBook(from: original) == .duplicate(of: book))
    }
}
