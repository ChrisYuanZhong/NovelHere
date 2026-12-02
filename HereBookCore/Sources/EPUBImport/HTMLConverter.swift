import CoreModel
import Foundation

/// One (X)HTML document converted to the internal model: what an EPUB chapter becomes, for
/// the other formats that carry their text as HTML (MOBI and AZW3, single HTML files).
public struct HTMLDocument: Sendable, Equatable {
    /// Normalized display text (`TextNormalizer`).
    public var text: String
    public var styleRuns: [ChapterContent.StyleRun]
    public var attachments: [ChapterContent.Attachment]
    /// Element id (and `<a name>`) -> UTF-16 offset in `text` of the first character at or
    /// after the element.
    public var anchors: [String: Int]
    /// Text of the first heading (or its `title` attribute if the heading is empty).
    public var headingTitle: String?
    /// `<head><title>`.
    public var documentTitle: String?

    public init(
        text: String = "", styleRuns: [ChapterContent.StyleRun] = [], attachments: [ChapterContent.Attachment] = [],
        anchors: [String: Int] = [:], headingTitle: String? = nil, documentTitle: String? = nil
    ) {
        self.text = text
        self.styleRuns = styleRuns
        self.attachments = attachments
        self.anchors = anchors
        self.headingTitle = headingTitle
        self.documentTitle = documentTitle
    }
}

/// The EPUB content converter, for other formats.
public enum HTMLConverter {
    /// Converts one document the way an EPUB chapter is converted.
    ///
    /// - Parameters:
    ///   - resolveResource: an href in the document (an image's `src`, a stylesheet's
    ///     `href`) to the name the book's `resource(named:)` takes; nil when the book has
    ///     no such resource.
    ///   - loadStylesheet: the bytes of a stylesheet by the name `resolveResource` gave;
    ///     nil when it cannot be read. The book's styles are taken from these, from
    ///     `<style>` elements and from `style` attributes (decision 70).
    /// - Returns: nil only when the bytes are no document at all.
    public static func convert(
        _ data: Data,
        resolveResource: @escaping (String) -> String?,
        loadStylesheet: @escaping (String) -> Data? = { _ in nil }
    ) -> HTMLDocument? {
        guard let converted = ContentConverter.convert(data, resolveResource: resolveResource) else { return nil }
        return HTMLDocument(
            text: converted.text, styleRuns: converted.styleRuns, attachments: converted.attachments,
            anchors: converted.anchors, headingTitle: converted.headingTitle, documentTitle: converted.documentTitle)
    }
}
