#if canImport(UIKit)
import UIKit

/// The paragraph style the chapter's string carries (see below).
typealias PlatformParagraphStyle = NSParagraphStyle
#elseif canImport(AppKit)
import AppKit

typealias PlatformParagraphStyle = NSParagraphStyle
#endif

// The chapter's attributed string is read by CoreText, which the paged reader lays pages
// out with. The font key is shared with the platform's (`kCTFontAttributeName` is `.font`,
// and a `CTFont` is a `UIFont`), and so is the paragraph-style key
// (`kCTParagraphStyleAttributeName` is `.paragraphStyle`), where CoreText reads an
// `NSParagraphStyle` as it reads its own `CTParagraphStyle`; the string carries the
// former, whose values can be set and read by name. That class is the only reason the
// module imports UIKit (AppKit on the Mac, where it is tested). The text colour is a
// `CGColor` under CoreText's own key.

extension NSAttributedString.Key {
    /// `kCTForegroundColorAttributeName`: the text colour CoreText draws with (a `CGColor`).
    static let coreTextForegroundColor = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
    /// `kCTLanguageAttributeName`: the text's language, for line breaking and glyph forms.
    static let coreTextLanguage = NSAttributedString.Key(kCTLanguageAttributeName as String)
    /// `kCTRunDelegateAttributeName`: the space an image takes in a line (`CTRunDelegate`).
    static let coreTextRunDelegate = NSAttributedString.Key(kCTRunDelegateAttributeName as String)
    /// The image a run delegate stands for (`LayoutImage`), drawn by `PageFrame`.
    static let readerLayoutImage = NSAttributedString.Key("HereBookReaderLayoutImage")
}

extension NSParagraphStyle {
    /// A paragraph style with the reader's values; the rest are the defaults.
    static func reader(
        lineSpacing: CGFloat = 0, paragraphSpacing: CGFloat = 0, spacingBefore: CGFloat = 0,
        firstLineIndent: CGFloat = 0, alignment: NSTextAlignment = .natural
    ) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.paragraphSpacing = paragraphSpacing
        style.paragraphSpacingBefore = spacingBefore
        style.firstLineHeadIndent = firstLineIndent
        style.alignment = alignment
        // An immutable copy: the chapter's string is read from several threads.
        return style.copy() as? NSParagraphStyle ?? style
    }
}
