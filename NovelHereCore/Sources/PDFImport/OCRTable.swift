import CoreML
import Foundation
import Vision

/// Only ask Vision for structure when several short labels sit beside wider
/// text. Ordinary pages keep the single text-recognition pass.
enum OCRTable {
    static func candidate(_ lines: [PDFTextLine], width: Double) -> Bool {
        guard (6...300).contains(lines.count), width > 0 else { return false }
        var pairs = 0
        for (a, b) in zip(lines, lines.dropFirst()) {
            let (left, right) = a.box.minX < b.box.minX ? (a, b) : (b, a)
            guard left.box.width < width * 0.28, right.box.width > width * 0.18,
                  right.box.minX - left.box.maxX > width * 0.025,
                  abs(left.box.midY - right.box.midY) <= max(left.box.height, right.box.height),
                  right.text.contains(where: \.isLetter) else { continue }
            pairs += 1
            if pairs >= 3 { return true }
        }
        return false
    }

    @available(iOS 26, macOS 26, *)
    static func read(_ page: PDFPageText, image: CGImage, language: String?) async -> PDFPageText {
        var request = RecognizeDocumentsRequest()
        request.textRecognitionOptions.automaticallyDetectLanguage = language == nil
        if let language { request.textRecognitionOptions.recognitionLanguages = [Locale.Language(identifier: language)] }
        // Background imports must not rely on GPU availability.
        for (stage, devices) in request.supportedComputeStageDevices {
            guard let cpu = devices.first(where: { if case .cpu = $0 { true } else { false } }) else { return page }
            request.setComputeDevice(cpu, for: stage)
        }
        guard let tables = try? await request.perform(on: image).first?.document.tables,
              tables.count == 1, let table = tables.first, table.columns.count == 2,
              (3...100).contains(table.rows.count) else { return page }
        func rect(_ region: NormalizedRegion) -> CGRect {
            region.boundingBox.cgRect.applying(.init(scaleX: page.width, y: page.height))
        }
        var cells: [[CGRect]] = []
        for row in table.rows {
            guard row.count == 2, row.allSatisfy({ $0.rowRange.count == 1 && $0.columnRange.count == 1 }) else { return page }
            cells.append(row.map { rect($0.content.boundingRegion) })
        }
        return reflow(page, bounds: rect(table.boundingRegion), cells: cells)
    }

    /// Use only cell geometry. Keep the original OCR words, and require every
    /// observation in the table to belong to exactly one nonempty cell.
    static func reflow(_ page: PDFPageText, bounds: CGRect, cells: [[CGRect]]) -> PDFPageText {
        let lines = page.lines
        func center(_ line: PDFTextLine) -> CGPoint {
            CGPoint(x: line.box.minX + line.box.width / 2, y: line.box.midY)
        }
        let indices = lines.indices.filter { bounds.contains(center(lines[$0])) }
        guard let first = indices.first, let last = indices.last, last - first + 1 == indices.count else { return page }
        var used = Set<Int>()
        var rows: [PDFTextLine] = []
        for row in cells {
            guard row.count == 2 else { return page }
            var parts: [String] = []
            var box = CGRect.null
            for cell in row {
                var text = ""
                for i in indices where cell.contains(center(lines[i])) {
                    let line = lines[i]
                    guard used.insert(i).inserted, line.box.width <= cell.width * 1.2 else { return page }
                    if !text.isEmpty, !CJK.nearestIsWide(in: text.unicodeScalars.reversed()),
                       !CJK.nearestIsWide(in: line.text.unicodeScalars) { text += " " }
                    text += line.text
                    box = box.union(CGRect(x: line.box.minX, y: line.box.minY, width: line.box.width, height: line.box.height))
                }
                guard !text.isEmpty else { return page }
                parts.append(text)
            }
            guard parts[0].count <= 48, parts[1].contains(where: \.isLetter) else { return page }
            let separator = CJK.nearestIsWide(in: parts[0].unicodeScalars.reversed()) ? "：" : ": "
            var line = PDFTextLine(text: parts.joined(separator: separator),
                                   box: PDFBox(x: box.minX, y: box.minY, width: box.width, height: box.height),
                                   spans: [], size: lines[first].size)
            line.tableRow = true
            rows.append(line)
        }
        guard used.count == indices.count else { return page }
        var result = page
        result.lines.replaceSubrange(first...last, with: rows)
        guard result.lines.reduce(0, { $0 + $1.text.utf16.count }) <= PDFPageReader.maxCharactersPerPage else { return page }
        return result
    }
}
