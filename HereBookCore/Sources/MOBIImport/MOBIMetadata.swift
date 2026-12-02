import CoreModel
import Foundation

/// The book's metadata from its headers. A combined file has two sets (the MOBI 6 book's
/// and the KF8 half's); the one read is asked first, the other fills what it lacks.
enum MOBIMetadata {
    /// - Parameters:
    ///   - headers: the header of the book read, then the other one of a combined file.
    ///   - cover: the cover's resource name, found by the book.
    static func make(
        headers: [MOBIHeader], palmName: [UInt8], fallbackTitle: String, cover: String?
    ) -> BookMetadata {
        func strings(_ type: Int) -> [String] {
            for header in headers {
                let values = header.exth.strings(type, encoding: header.encoding)
                if !values.isEmpty { return values }
            }
            return []
        }
        let fullName = headers.lazy
            .compactMap { header in header.fullName.map { TextNormalizer.normalizeLine(header.encoding.string($0)) } }
            .first { !$0.isEmpty }
        let palmTitle = TextNormalizer.normalizeLine(
            String(decoding: palmName, as: UTF8.self).replacingOccurrences(of: "_", with: " "))
        let title = strings(EXTHRecords.updatedTitle).first ?? fullName ?? (palmTitle.isEmpty ? nil : palmTitle) ?? fallbackTitle
        let authors = strings(EXTHRecords.author)
        let language = strings(EXTHRecords.language).first
            ?? headers.lazy.compactMap { languageTag(locale: $0.locale) }.first
        let identifier = strings(EXTHRecords.isbn).first ?? strings(EXTHRecords.asin).first
        return BookMetadata(
            title: title, author: authors.isEmpty ? nil : authors.joined(separator: ", "), language: language,
            identifier: identifier, coverResource: cover)
    }

    /// A BCP 47 tag for the MOBI header's locale, a Windows language identifier: the
    /// primary language in the low 10 bits, the region (sublanguage) above them. Chinese gets
    /// its region, since the reader tells simplified from traditional by it; other languages
    /// are given by language alone.
    static func languageTag(locale: Int) -> String? {
        let primary = locale & 0x3FF
        let region = (locale >> 10) & 0x3F
        if primary == 0x04 {
            switch region {
            case 1: return "zh-TW"
            case 2: return "zh-CN"
            case 3: return "zh-HK"
            case 4: return "zh-SG"
            case 5: return "zh-MO"
            default: return "zh"
            }
        }
        return primaryLanguages[primary]
    }

    private static let primaryLanguages: [Int: String] = [
        0x01: "ar", 0x02: "bg", 0x03: "ca", 0x05: "cs", 0x06: "da", 0x07: "de", 0x08: "el", 0x09: "en",
        0x0A: "es", 0x0B: "fi", 0x0C: "fr", 0x0D: "he", 0x0E: "hu", 0x0F: "is", 0x10: "it", 0x11: "ja",
        0x12: "ko", 0x13: "nl", 0x14: "nb", 0x15: "pl", 0x16: "pt", 0x18: "ro", 0x19: "ru", 0x1A: "hr",
        0x1B: "sk", 0x1D: "sv", 0x1E: "th", 0x1F: "tr", 0x21: "id", 0x22: "uk", 0x2A: "vi",
    ]
}

/// Which chapters listening may skip. EPUB's rule (`FrontMatterHeuristic`) is internal to
/// its module; these are the two parts of it that MOBI books give the facts for: a chapter
/// the guide declares a cover, title page, contents or copyright page (when it is short),
/// and a chapter that only shows pictures (the cover page).
enum MOBIFrontMatter {
    /// As EPUB's: a guide entry pointing into a book without page breaks must not hide it.
    static let declaredLimit = 2000

    static func isFrontMatter(
        index: Int, text: String, attachments: [ChapterContent.Attachment], declaredTypes: Set<String>, cover: String?
    ) -> Bool {
        // Units that are neither whitespace nor attachment placeholders; only "how short"
        // matters, so counting stops past the limit.
        var length = 0
        for scalar in text.unicodeScalars where scalar != "\u{FFFC}" && !scalar.properties.isWhitespace {
            length += scalar.value > 0xFFFF ? 2 : 1
            if length > declaredLimit { return false }
        }
        if !declaredTypes.isDisjoint(with: GuideTypes.frontMatter) { return true }
        guard length == 0 else { return false }
        return index == 0 || (cover.map { cover in attachments.contains { $0.resourceName == cover } } ?? false)
    }
}
