import Foundation

/// The names `MOBIBook.resource(named:)` takes, as chapters' attachments and the cover
/// carry them:
///
/// - `image:<record>`: the image in that record of the file (the absolute PalmDB record
///   number, the same for both halves of a combined file);
/// - `flow:<number>`: a KF8 flow other than the text (a stylesheet).
///
/// The names stay valid for the same file, so the library can re-open a book later just to
/// read an image.
enum MOBIResourceName: Equatable {
    case image(record: Int)
    case flow(Int)

    /// What a MOBI 6 `<img recindex="N">` is rewritten to before the HTML is parsed, since
    /// the converter reads `src`.
    static let recordIndexScheme = "mobi-recindex:"

    var name: String {
        switch self {
        case .image(let record): "image:\(record)"
        case .flow(let number): "flow:\(number)"
        }
    }

    init?(_ name: String) {
        if name.hasPrefix("image:"), let record = Int(name.dropFirst(6)), record >= 0 {
            self = .image(record: record)
        } else if name.hasPrefix("flow:"), let number = Int(name.dropFirst(5)), number > 0 {
            self = .flow(number)
        } else {
            return nil
        }
    }
}

/// Image records are told apart from the other records that share their numbering (fonts,
/// FLIS, FCIS, RESC, DATP, ...) by their first bytes.
enum ImageSignature {
    /// Enough of a record to recognize it.
    static let headLength = 12

    static func isImage(_ head: [UInt8]) -> Bool {
        if head.starts(with: [0xFF, 0xD8, 0xFF]) { return true }
        if head.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return true }
        if head.starts(with: Array("GIF8".utf8)) { return true }
        if head.starts(with: Array("BM".utf8)), head.count >= 6 { return true }
        return head.count >= 12 && head.starts(with: Array("RIFF".utf8)) && head[8..<12].elementsEqual("WEBP".utf8)
    }
}
