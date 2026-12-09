import Foundation
import CoreModel

/// Decides whether a spine item is front matter (cover, title page, copyright page, colophon,
/// maker's notes) that listening may skip.
///
/// A chapter is front matter when one of these holds. "Length" is the number of UTF-16 units
/// of its text that are neither whitespace nor attachment placeholders.
///
/// 0. **Navigation document**: it is the EPUB 3 nav document itself, listed in the spine, and
///    its text outside the `<nav>` elements is at most `declaredLimit` long (a one-file book
///    may open with its contents list).
/// 1. **Declared**: the OPF `<guide>`, the EPUB 3 `landmarks` nav, or an `epub:type` on the
///    document's `<body>` / opening wrapper names it a cover, title page, contents page,
///    copyright page, colophon or imprint — and its length is at most `declaredLimit`. The limit
///    keeps a guide entry that points into a single-file book from hiding the whole book.
/// 2. **Cover page**: it has no text at all and is the first spine item, or is `linear="no"`,
///    or shows the book's cover image.
/// 3. **Keywords**: it sits in the first `leadingItems` or last `trailingItems` spine positions,
///    its length is at most `keywordLimit`, and one of its titles (TOC label, first heading,
///    `<title>`) contains a front-matter keyword; or its length is at most `noticeLimit` and
///    the text itself contains one of the unambiguous keywords.
///
/// MOBI and AZW3 books take the same rule, their chapters for spine items and their guide for
/// the declared types (`MOBIBook`).
package enum FrontMatterHeuristic {
    package struct Input {
        var spineIndex: Int
        var spineCount: Int
        var isLinear: Bool
        /// Lowercased guide / landmark / epub:type values that apply to this item.
        var declaredTypes: Set<String>
        var titles: [String]
        var text: String
        var showsCoverImage: Bool
        /// The text's length outside `<nav>` elements (`ConvertedDocument.lengthOutsideNavigation`).
        var lengthOutsideNavigation = 0

        package init(
            spineIndex: Int, spineCount: Int, isLinear: Bool, declaredTypes: Set<String>, titles: [String],
            text: String, showsCoverImage: Bool, lengthOutsideNavigation: Int = 0
        ) {
            self.spineIndex = spineIndex
            self.spineCount = spineCount
            self.isLinear = isLinear
            self.declaredTypes = declaredTypes
            self.titles = titles
            self.text = text
            self.showsCoverImage = showsCoverImage
            self.lengthOutsideNavigation = lengthOutsideNavigation
        }
    }

    /// The largest of the limits.
    static let declaredLimit = 2000
    static let keywordLimit = 1500
    static let noticeLimit = 300
    static let leadingItems = 8
    static let trailingItems = 3

    /// Marks the spine item that is the navigation document; not a value books use.
    static let navigationDocumentType = "x-navigation-document"

    static let frontMatterTypes: Set<String> = [
        "cover", "title-page", "titlepage", "halftitlepage", "toc", "copyright-page", "colophon", "imprint",
    ]

    /// Matched anywhere in a title.
    static let cjkKeywords = ["封面", "版权", "版權", "制作说明", "製作說明", "制作信息", "製作信息", "扉页", "扉頁"]
    /// Matched as whole words in a lowercased title.
    static let wordKeywords = ["copyright", "cover", "title page", "titlepage", "colophon"]
    /// Unambiguous enough to be looked for in a very short page's own text.
    static let textKeywords = ["版权", "版權", "制作说明", "製作說明", "制作信息", "製作信息", "copyright", "all rights reserved"]

    package static func isFrontMatter(_ input: Input) -> Bool {
        if input.declaredTypes.contains(navigationDocumentType), input.lengthOutsideNavigation <= declaredLimit {
            return true
        }

        // Only "how short" matters, so counting stops once the text is past every limit.
        var length = 0
        for scalar in input.text.unicodeScalars where scalar != "\u{FFFC}" && !scalar.properties.isWhitespace {
            length += scalar.value > 0xFFFF ? 2 : 1
            if length > declaredLimit { return false }
        }

        if !input.declaredTypes.isDisjoint(with: frontMatterTypes), length <= declaredLimit {
            return true
        }
        if length == 0, input.spineIndex == 0 || !input.isLinear || input.showsCoverImage {
            return true
        }

        let nearEdge = input.spineIndex < leadingItems || input.spineIndex >= input.spineCount - trailingItems
        guard nearEdge else { return false }
        if length <= keywordLimit, input.titles.contains(where: titleHasKeyword) {
            return true
        }
        if length > 0, length <= noticeLimit {
            let text = input.text.lowercased()
            return textKeywords.contains { text.contains($0) }
        }
        return false
    }

    static func titleHasKeyword(_ title: String) -> Bool {
        let lowered = title.lowercased()
        if cjkKeywords.contains(where: { lowered.contains($0) }) { return true }
        // Whole words only, so that "Discovery" or "Undercover" do not count.
        let words = String(lowered.map { $0.isLetter || $0.isNumber ? $0 : " " }).split(separator: " ")
        let padded = " " + words.joined(separator: " ") + " "
        return wordKeywords.contains { padded.contains(" " + $0 + " ") }
    }
}
