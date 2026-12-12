import CoreModel
import Foundation
import NaturalLanguage

/// The language of a book that declares none (every TXT and PDF book, and an EPUB, FB2,
/// DOCX, RTF, HTML or Markdown book without a language tag), told from its text at import
/// and stored as `BookMetadata.language`, so the on-device voice (`LocalVoiceSelection`)
/// and the reader's fonts follow it. A book that declares a language keeps it.
enum LanguageDetection {
    /// The least confidence `NLLanguageRecognizer` must give the language it finds; below
    /// it the book stays without one (and is read as Chinese, the language NovelHere is made
    /// for).
    static let minimumConfidence = 0.5

    /// True when the book's own tag names no language: none, empty, or "und".
    static func isUndeclared(_ language: String?) -> Bool {
        let tag = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return tag.isEmpty || tag == "und"
    }

    /// The BCP 47 tag of the text's language; nil when it cannot be told with
    /// `minimumConfidence`. Chinese is "zh-CN" for simplified and "zh-TW" for traditional
    /// characters: tags the system's Mandarin voices carry, so the voice picked for the book
    /// is a Mandarin one of its script (not a Cantonese "zh-HK" voice).
    static func language(of sample: String) -> String? {
        guard !sample.isEmpty else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        guard let language = recognizer.dominantLanguage, language != .undetermined,
              let confidence = recognizer.languageHypotheses(withMaximum: 1)[language],
              confidence >= minimumConfidence
        else { return nil }
        switch language {
        case .simplifiedChinese: return "zh-CN"
        case .traditionalChinese: return "zh-TW"
        default: return language.rawValue
        }
    }
}

/// What `LanguageDetection` reads of a book: the start of each chapter that is not front
/// matter (a copyright page is often in another language than the book), up to
/// `chapterLength` characters from each and `totalLength` in all; the front matter's only
/// when the book has nothing else.
struct LanguageSample {
    static let chapterLength = 1_000
    static let totalLength = 4_000

    private var body = Part()
    private var frontMatter = Part()

    mutating func add(_ chapter: ChapterContent) {
        if chapter.isFrontMatter {
            frontMatter.append(chapter.text)
        } else {
            body.append(chapter.text)
        }
    }

    var text: String { body.text.isEmpty ? frontMatter.text : body.text }

    private struct Part {
        var text = ""
        /// Characters in `text`.
        var length = 0

        mutating func append(_ chapterText: String) {
            let room = LanguageSample.totalLength - length
            guard room > 0 else { return }
            var part = String(chapterText.prefix(min(LanguageSample.chapterLength, room)))
            part.removeAll { $0 == ChapterContent.attachmentPlaceholder }
            guard !part.isEmpty else { return }
            if !text.isEmpty {
                text.append("\n")
                length += 1
            }
            text.append(part)
            length += part.count
        }
    }
}
