import CoreModel
import Foundation

/// What a PDF says about itself before its pages are read: the header, an encryption
/// dictionary, and the title and author in its document information.
enum PDFFileFacts {
    /// "%PDF-" within the first 1,024 bytes, where the PDF specification lets readers find
    /// it (ISO 32000-1, annex H: some files carry a few bytes of junk before the header).
    static func looksLikePDF(_ head: Data) -> Bool {
        let marker = Array("%PDF-".utf8)
        let bytes = Array(head.prefix(1_024))
        guard bytes.count >= marker.count else { return false }
        return (0...(bytes.count - marker.count)).contains { start in
            bytes[start..<start + marker.count].elementsEqual(marker)
        }
    }

    /// How much of each end of the file is searched for an encryption dictionary.
    static let encryptionScanBytes = 256 * 1_024

    /// The trailer (or cross-reference stream) names an encryption dictionary: a file
    /// PDFKit cannot open that has one is protected rather than broken.
    static func mentionsEncryption(_ data: Data) -> Bool {
        let marker = Data("/Encrypt".utf8)
        return data.prefix(encryptionScanBytes).range(of: marker) != nil
            || data.suffix(encryptionScanBytes).range(of: marker) != nil
    }

    /// A document title worth showing: what word processors and layout programs leave
    /// ("Microsoft Word - draft.docx", "Untitled-1", a file name) is none.
    static func title(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var title = TextNormalizer.normalizeLine(raw)
        for prefix in ["Microsoft Word - ", "Microsoft PowerPoint - "] where title.lowercased().hasPrefix(prefix.lowercased()) {
            title = String(title.dropFirst(prefix.count))
        }
        let extensions = ["doc", "docx", "rtf", "txt", "pdf", "indd", "odt", "pages", "tex", "dvi", "ps", "qxd", "qxp", "wpd", "html", "htm"]
        if let dot = title.lastIndex(of: "."), extensions.contains(title[title.index(after: dot)...].lowercased()) {
            return nil
        }
        let lowered = title.lowercased()
        let placeholders = ["untitled", "document", "title", "no title", "unknown", "无标题", "未命名"]
        if title.isEmpty || placeholders.contains(lowered) || lowered.hasPrefix("untitled-") || lowered.hasPrefix("document1") {
            return nil
        }
        return title
    }

    static func author(_ raw: Any?) -> String? {
        let text: String?
        switch raw {
        case let string as String: text = string
        case let strings as [String]: text = strings.joined(separator: ", ")
        default: text = nil
        }
        let author = text.map(TextNormalizer.normalizeLine) ?? ""
        let placeholders = ["unknown", "administrator", "admin", "user"]
        return author.isEmpty || placeholders.contains(author.lowercased()) ? nil : author
    }
}
