import Foundation

/// The file extension a cover image is stored under (`cover.<ext>`), told by its bytes,
/// not by the name or media type the book gives it. Called once per EPUB import.
///
/// The raster types of the EPUB core media types: JPEG, PNG, GIF and WebP. Anything else
/// (an SVG cover, a broken file) is not stored, and the book has no cover.
enum CoverImageType {
    static func fileExtension(of data: Data) -> String? {
        let bytes = [UInt8](data.prefix(12))
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "png" }
        if bytes.starts(with: Array("GIF87a".utf8)) || bytes.starts(with: Array("GIF89a".utf8)) { return "gif" }
        if bytes.count == 12, bytes.starts(with: Array("RIFF".utf8)), bytes[8..<12].elementsEqual("WEBP".utf8) {
            return "webp"
        }
        return nil
    }
}
