/// What lies over the reader's text besides the text (PLAN 10 Reader, 6.11): whether the
/// reader's bars are shown, whether they stay shown (with VoiceOver on), and whether
/// 回到朗读位置 is up. The page's footer gives way to the bars and to that button, which
/// takes the footer's band; text kept under bars that stay is laid out between them. The
/// scrolling text has no footer: there, only bars that stay change where the text goes.
struct ReaderChrome: Equatable {
    var barsShown = false
    /// The bars cannot be hidden (VoiceOver): no line goes under them.
    var barsPinned = false
    var returnButtonShown = false

    /// The footer's chapter title and page number are hidden: under bars that come and
    /// go, and under the button. Bars that stay leave it room above them.
    var hidesFooter: Bool { (barsShown && !barsPinned) || returnButtonShown }
}
