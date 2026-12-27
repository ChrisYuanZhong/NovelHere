import CoreGraphics
import CoreML
import Foundation
import ImageIO
import PDFKit
import Vision

/// Settings for a single pending import. The caller supplies a private directory unique
/// to the source bytes, language and configuration version, retained across relaunches.
public struct PDFOCRSettings: Sendable {
    public let directory: URL
    public let language: String?
    public let progress: @Sendable (Int, Int) -> Void
    /// Bump when rendering or recognition changes, so callers invalidate old jobs.
    public static let configurationVersion = 1
    /// Bounds each bitmap to at most 16 MB (RGBA), released after each page.
    public static let maxRenderPixels = 2_048

    /// Ask the same Vision revision and recognition level used by preview and import.
    public static func supportedLanguages() throws -> [String] {
        try recognitionRequest().supportedRecognitionLanguages()
    }

    fileprivate static func recognitionRequest() -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.revision = VNRecognizeTextRequestRevision3
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        return request
    }

    private let textlessPages: IndexSet?

    func previewIndex(pageCount: Int) -> Int {
        let interior = pageCount / 3
        guard let pages = textlessPages else { return interior }
        return pages.integerGreaterThanOrEqualTo(interior) ?? pages.last ?? interior
    }

    func needsRecognition(_ page: PDFPageText) -> Bool {
        textlessPages?.contains(page.index) ?? !PDFOCRReader.hasUsableText(page)
    }

    public init(directory: URL, language: String?, textlessPages: IndexSet? = nil, progress: @escaping @Sendable (Int, Int) -> Void) {
        self.textlessPages = textlessPages
        self.directory = directory
        self.language = language
        self.progress = progress
    }
}

public struct PDFOCRPreview: Sendable {
    public let image: Data
    public let text: String
    public let pageIndex: Int
    public let pageCount: Int
}

public enum PDFOCRError: Error, Sendable, Equatable {
    /// The page index is zero based.
    case page(Int)
    case storage
}

enum PDFOCRReader {
    /// Vision boxes measure ink, not font size. A line with descenders can look
    /// larger than its neighbors. Estimate a single em for layout, retaining all
    /// coordinates and leaving native PDF text and its formatting untouched.
    static func normalizeBody(in pages: inout [PDFPageText]) throws {
        let nativeSize = BodyProfile(pages: pages.filter { !$0.recognized }).size
        let em = nativeSize > 0 ? nativeSize : BodyProfile(pages: pages).size
        guard em > 0 else { return }
        for index in pages.indices where pages[index].recognized {
            try Task.checkCancellation()
            for line in pages[index].lines.indices {
                pages[index].lines[line].size = em
                let length = pages[index].lines[line].text.utf16.count
                pages[index].lines[line].spans = [PDFTextSpan(range: 0..<length, style: PDFTextStyle(size: em))]
            }
        }
    }

    static func hasUsableText(_ page: PDFPageText) -> Bool {
        page.lines.contains { line in
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return !text.isEmpty && !PageNumberPattern.matches(text)
        }
    }

    static func image(of page: PDFPage, index: Int) throws -> Data {
        try Task.checkCancellation()
        guard let image = CoverRenderer.png(try bitmap(of: page, index: index)) else { throw PDFOCRError.page(index) }
        return image
    }

    private static func bitmap(of page: PDFPage, index: Int) throws -> CGImage {
        guard let ref = page.pageRef,
              let image = CoverRenderer.image(of: ref, maxPixels: PDFOCRSettings.maxRenderPixels)
        else { throw PDFOCRError.page(index) }
        return image
    }

    static func read(_ page: PDFPage, index: Int, settings: PDFOCRSettings, image: Data? = nil,
                     tableImage: ((CGImage) -> Void)? = nil) throws -> PDFPageText {
        try Task.checkCancellation()
        let bitmap: CGImage
        if let image {
            guard let source = CGImageSourceCreateWithData(image as CFData, nil),
                  let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw PDFOCRError.page(index) }
            bitmap = decoded
        } else { bitmap = try Self.bitmap(of: page, index: index) }
        let request = PDFOCRSettings.recognitionRequest()
        request.automaticallyDetectsLanguage = settings.language == nil
        if let language = settings.language { request.recognitionLanguages = [language] }
        // Continued processing on iOS may have no GPU entitlement. Select the CPU for
        // every stage, instead of allowing Vision to choose an unavailable GPU.
        do {
            for (stage, devices) in try request.supportedComputeStageDevices {
                guard let cpu = devices.first(where: { if case .cpu = $0 { return true }; return false }) else {
                    throw PDFOCRError.page(index)
                }
                request.setComputeDevice(cpu, for: stage)
            }
            try VNImageRequestHandler(cgImage: bitmap, orientation: .up).perform([request])
        } catch {
            try Task.checkCancellation()
            throw PDFOCRError.page(index)
        }
        try Task.checkCancellation()
        let transform = page.transform(for: .cropBox)
        let shown = page.bounds(for: .cropBox).applying(transform).standardized
        guard shown.isFiniteRect, shown.width > 0, shown.height > 0 else { throw PDFOCRError.page(index) }
        let width = Double(shown.width), height = Double(shown.height)
        // Vision's normalized boxes have the same bottom-left origin as PDFKit display
        // coordinates. The rendered image already applies crop and page rotation.
        let ordered = (request.results ?? []).sorted {
            if $0.boundingBox.midY != $1.boundingBox.midY { return $0.boundingBox.midY > $1.boundingBox.midY }
            return $0.boundingBox.minX < $1.boundingBox.minX
        }
        var rows: [[VNRecognizedTextObservation]] = []
        for observation in ordered {
            if let anchor = rows.last?.first,
               abs(anchor.boundingBox.midY - observation.boundingBox.midY) <= min(anchor.boundingBox.height, observation.boundingBox.height) * 0.4 {
                rows[rows.count - 1].append(observation)
            } else { rows.append([observation]) }
        }
        let observations = rows.flatMap { $0.sorted { $0.boundingBox.minX < $1.boundingBox.minX } }
        var lines: [PDFTextLine] = []
        var characters = 0
        for observation in observations {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let box = observation.boundingBox
            guard box.isFiniteRect else { throw PDFOCRError.page(index) }
            let rect = PDFBox(x: Double(box.minX) * width, y: Double(box.minY) * height,
                              width: Double(box.width) * width, height: Double(box.height) * height)
            // Vision reports glyph bounds; the reflow engine needs a consistent effective
            // type size. No confidence-based corrections or second recognition pass.
            let style = PDFTextStyle(size: max(1, rect.height))
            var builder = LineBuilder()
            builder.append(candidate.string, pageRange: NSRange(location: 0, length: candidate.string.utf16.count), style: style)
            if var (line, _) = builder.finish(box: rect) {
                line.recognitionConfidence = candidate.confidence
                characters += line.text.utf16.count
                guard characters <= PDFPageReader.maxCharactersPerPage, lines.count < PDFPageReader.maxLinesPerPage else {
                    throw PDFOCRError.page(index)
                }
                lines.append(line)
            }
        }
        if let tableImage, OCRTable.candidate(lines, width: width) { tableImage(bitmap) }
        return PDFPageText(index: index, width: width, height: height, lines: lines, recognized: true)
    }
}

/// Each atomic page file is independently durable. A partial write never marks a page
/// complete; after interruption the next run starts from the first absent page.
struct PDFOCRCheckpoint {
    private struct Manifest: Codable, Equatable {
        var version: Int
        var language: String?
        var pageCount: Int
    }
    let directory: URL

    init(settings: PDFOCRSettings, pageCount: Int) throws {
        directory = settings.directory
        let manifest = Manifest(version: PDFOCRSettings.configurationVersion, language: settings.language, pageCount: pageCount)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("ocr-manifest.json")
            if FileManager.default.fileExists(atPath: url.path) {
                guard try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url)) == manifest else { throw PDFOCRError.storage }
            } else {
                try JSONEncoder().encode(manifest).write(to: url, options: .atomic)
            }
        } catch { throw PDFOCRError.storage }
    }

    func page(at index: Int) throws -> PDFPageText? {
        let url = file(index)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            let page = try JSONDecoder().decode(PDFPageText.self, from: Data(contentsOf: url))
            guard page.index == index, page.width.isFinite, page.height.isFinite,
                  page.width >= 0, page.height >= 0,
                  page.lines.count <= PDFPageReader.maxLinesPerPage,
                  page.lines.reduce(0, { $0 + $1.text.utf16.count }) <= PDFPageReader.maxCharactersPerPage
            else { return nil }
            return page
        } catch is DecodingError {
            // A single corrupt checkpoint can be regenerated from the verified private copy.
            return nil
        } catch { throw PDFOCRError.storage }
    }

    func save(_ page: PDFPageText) throws {
        do { try JSONEncoder().encode(page).write(to: file(page.index), options: .atomic) }
        catch { throw PDFOCRError.storage }
    }

    private func file(_ index: Int) -> URL { directory.appendingPathComponent("ocr-page-\(index).json") }
}
