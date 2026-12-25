import BookLibrary
import PDFImport
import Testing
import UIKit

/// Hosted by the app so this exercises the actual iOS Vision runtime on hardware.
struct OCRDeviceTests {
    @Test func imageOnlyPDFSupportsAutomaticAndExplicitLanguage() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Garden.pdf")
        let bounds = CGRect(x: 0, y: 0, width: 420, height: 600)
        let image = UIGraphicsImageRenderer(bounds: bounds).image { context in
            UIColor.white.setFill()
            context.fill(bounds)
            ("The quiet garden is full of flowers." as NSString).draw(
                at: CGPoint(x: 24, y: 120), withAttributes: [.font: UIFont.systemFont(ofSize: 22), .foregroundColor: UIColor.black])
        }
        try UIGraphicsPDFRenderer(bounds: bounds).writePDF(to: url) { context in
            context.beginPage()
            image.draw(in: bounds)
        }
        let pending = root.appendingPathComponent("pending")
        let draft = try await ScanImport.prepare(from: url, in: pending)
        try FileManager.default.removeItem(at: url)
        for language: String? in [nil, "en-US"] {
            let preview = try draft.preview(language: language, pageIndex: 0)
            #expect(preview.text.contains("quiet garden"))
        }
        _ = try draft.confirmed(language: "en-US")
        let recovered = try #require(ScanImport.recover(in: pending).first)
        #expect(try recovered.preview(language: "en-US", pageIndex: 0).text.contains("quiet garden"))
    }
}
