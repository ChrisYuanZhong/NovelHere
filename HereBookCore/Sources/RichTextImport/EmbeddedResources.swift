import Foundation

/// The images (and stylesheets) a single file carries inside itself as `data:` URIs
/// (RFC 2397), collected while the file is converted and served by the book's
/// `resource(named:)` afterwards. Only the file is imported, so these are the only images
/// an HTML or Markdown book can have.
///
/// Names are given in the order the URIs are first met ("image-1.png", "style-1.css"), so
/// converting the same file again gives the same names: the library re-opens the source to
/// read images by name. The same bytes met twice get one name. Used during one conversion,
/// on one thread.
final class EmbeddedResources {
    /// Largest resource kept, decoded. libxml2 refuses longer attribute values anyway.
    static let maxResourceBytes = 16 << 20
    /// Most bytes kept for one book; URIs after that are dropped.
    static let maxTotalBytes = 64 << 20
    /// Most resources kept for one book.
    static let maxCount = 10_000

    private(set) var resources: [String: Data] = [:]
    private var namesByContent: [Data: String] = [:]
    private var totalBytes = 0
    private var imageCount = 0
    private var stylesheetCount = 0

    /// The resource name for a `data:` URI holding an image (PNG, JPEG, GIF, WebP, BMP, TIFF,
    /// HEIF or AVIF, told by its bytes) or a stylesheet; nil for any other reference, an
    /// undecodable URI or one over the limits.
    func register(_ reference: String) -> String? {
        guard let (kind, data) = Self.decode(reference) else { return nil }
        if let name = namesByContent[data] { return name }
        guard resources.count < Self.maxCount, totalBytes + data.count <= Self.maxTotalBytes else { return nil }
        let name: String
        switch kind {
        case .stylesheet:
            stylesheetCount += 1
            name = "style-\(stylesheetCount).css"
        case .image(let fileExtension):
            imageCount += 1
            name = "image-\(imageCount).\(fileExtension)"
        }
        resources[name] = data
        namesByContent[data] = name
        totalBytes += data.count
        return name
    }

    /// The stylesheet a name stands for; nil for an image or an unknown name.
    func stylesheet(named name: String) -> Data? {
        name.hasPrefix("style-") ? resources[name] : nil
    }

    enum Kind: Equatable {
        case image(fileExtension: String)
        case stylesheet
    }

    /// The kind and bytes of a `data:` URI; nil when it is not one this book keeps.
    static func decode(_ reference: String) -> (Kind, Data)? {
        let trimmed = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count > 5, trimmed.prefix(5).lowercased() == "data:", let comma = trimmed.firstIndex(of: ",") else {
            return nil
        }
        let header = trimmed[trimmed.index(trimmed.startIndex, offsetBy: 5)..<comma].lowercased()
        let payload = trimmed[trimmed.index(after: comma)...]
        let parameters = header.split(separator: ";", omittingEmptySubsequences: false)
        let mediaType = parameters.first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        let isBase64 = parameters.dropFirst().contains { $0.trimmingCharacters(in: .whitespaces) == "base64" }
        // Decoded base64 is three quarters of its length: refuse what is too long before decoding.
        guard payload.utf8.count / 4 * 3 <= maxResourceBytes else { return nil }

        let data: Data?
        if isBase64 {
            data = Data(base64Encoded: String(payload), options: .ignoreUnknownCharacters)
                ?? String(payload).removingPercentEncoding.flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
        } else {
            data = String(payload).removingPercentEncoding.map { Data($0.utf8) }
        }
        guard let data, !data.isEmpty, data.count <= maxResourceBytes else { return nil }
        if mediaType == "text/css" { return (.stylesheet, data) }
        guard mediaType.hasPrefix("image/"), let fileExtension = imageExtension(of: data) else { return nil }
        return (.image(fileExtension: fileExtension), data)
    }

    /// The file extension of an image the reader can show, told by its first bytes; nil for
    /// anything else (SVG among them: it would need a renderer, and it can hold scripts).
    static func imageExtension(of data: Data) -> String? {
        let head = [UInt8](data.prefix(12))
        func starts(_ bytes: [UInt8], at offset: Int = 0) -> Bool {
            head.count >= offset + bytes.count && Array(head[offset..<(offset + bytes.count)]) == bytes
        }
        if starts([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "png" }
        if starts([0xFF, 0xD8, 0xFF]) { return "jpg" }
        if starts(Array("GIF8".utf8)) { return "gif" }
        if starts(Array("RIFF".utf8)), starts(Array("WEBP".utf8), at: 8) { return "webp" }
        if starts(Array("BM".utf8)) { return "bmp" }
        if starts([0x49, 0x49, 0x2A, 0x00]) || starts([0x4D, 0x4D, 0x00, 0x2A]) { return "tiff" }
        if starts(Array("ftyp".utf8), at: 4) {
            if starts(Array("avif".utf8), at: 8) { return "avif" }
            if ["heic", "heix", "mif1"].contains(where: { starts(Array($0.utf8), at: 8) }) { return "heic" }
        }
        return nil
    }
}
