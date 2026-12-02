import CoreModel
import EPUBImport
import Foundation

/// A whole document in the internal model, before it is cut into chapters
/// (`ChapterSplitter`): what each of the three converters produces.
struct RichDocument: Sendable, Equatable {
    /// Normalized display text (`TextNormalizer`).
    var text: String
    /// As `ChapterContent.StyleRun.stored(_:in:)` leaves them.
    var styleRuns: [ChapterContent.StyleRun]
    var attachments: [ChapterContent.Attachment]
    /// Anchor id -> UTF-16 offset in `text`.
    var anchors: [String: Int]

    init(
        text: String, styleRuns: [ChapterContent.StyleRun] = [], attachments: [ChapterContent.Attachment] = [],
        anchors: [String: Int] = [:]
    ) {
        self.text = text
        self.styleRuns = styleRuns
        self.attachments = attachments
        self.anchors = anchors
    }

    init(_ chapter: ChapterTextBuilder.Chapter) {
        self.init(text: chapter.text, styleRuns: chapter.styleRuns, attachments: chapter.attachments, anchors: chapter.anchors)
    }

    init(_ document: HTMLDocument) {
        self.init(
            text: document.text, styleRuns: ChapterContent.StyleRun.stored(document.styleRuns, in: document.text),
            attachments: document.attachments, anchors: document.anchors)
    }

    /// A heading's or a paragraph's text as a title: one line, without attachment placeholders.
    static func title(of text: String) -> String {
        var title = text
        title.removeAll { $0 == ChapterContent.attachmentPlaceholder }
        return TextNormalizer.normalizeLine(title)
    }
}
