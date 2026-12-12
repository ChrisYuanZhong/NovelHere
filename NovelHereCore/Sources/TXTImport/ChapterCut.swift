/// The sizes a TXT book is cut into chapters by (PLAN 4.2), in one place for the formats
/// that cut theirs as TXT's (PLAN 4.8, 4.9): a PDF without an outline, FB2 and DOCX books
/// in parts, DOCX, RTF, HTML and Markdown. Lengths are in UTF-16 units; an importer's
/// options may set others.
public enum ChapterCut {
    /// Longest line (or paragraph) that may be a heading.
    public static let maxTitleLength = 60
    /// Size of the parts a long stretch is cut into. A part holds whole paragraphs up to
    /// this size (one longer paragraph stays whole); a part under a quarter of it takes the
    /// next paragraph whatever its length, so a heading never stands alone as a part; and a
    /// remainder under a quarter of it joins the last part.
    public static let splitLength = 6_000
    /// A stretch between two headings (or text without headings) longer than this is cut
    /// into parts; it is also the longest chapter, so a longer section that holds chapters
    /// is a part (FB2, DOCX).
    public static let maxChapterLength = 20_000
    /// Untitled front text (title, author, blurb) of at most this length is front matter.
    public static let frontMatterMaxLength = 1_000
    /// This many headings in a row with no text between them are a contents list.
    public static let contentsListMinimum = 3
}
