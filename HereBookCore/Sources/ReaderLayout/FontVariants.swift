import CoreText
import Foundation

/// A font's variants (bold, italic, one weight heavier), each asked of CoreText once per
/// process and kept. CoreText answers such a question for PingFang by asking the system's
/// font registry over XPC; many chapters set at the same time (the package's tests, run in
/// parallel) asked together and the registry stopped answering, every thread waiting for its
/// reply (seen on the Mac). Here one question is asked at a time, and a chapter's hundred
/// emphasised runs ask it once.
///
/// A variant is known by the font's PostScript name, size and file, so an imported font
/// imported again (a new file) is asked anew.
enum FontVariants {
    // Recursive: one variant is made from another (a heavier face falls back to the bold).
    private static let lock = NSRecursiveLock()
    nonisolated(unsafe) private static var kept: [String: CTFont] = [:]

    /// The variant `kind` of `font`, made by `make` the first time it is asked for.
    static func variant(_ kind: String, of font: CTFont, make: () -> CTFont) -> CTFont {
        let file = (CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL)?.path ?? ""
        let key = "\(kind) \(CTFontCopyPostScriptName(font)) \(CTFontGetSize(font)) \(file)"
        lock.lock()
        defer { lock.unlock() }
        if let font = kept[key] { return font }
        let made = make()
        kept[key] = made
        return made
    }
}
