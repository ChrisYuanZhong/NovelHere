import CoreGraphics

/// What lies over the reader's text besides the text (PLAN 10 Reader, 6.11): whether the
/// reader's bars are shown, whether they stay shown (with VoiceOver on), whether
/// 回到朗读位置 is up, and whether a sheet covers the reader. The page's footer gives way to
/// the bars and to that button, which takes the footer's band; text kept under bars that
/// stay is laid out between them. The scrolling text has no footer: there, only bars that
/// stay change where the text goes.
struct ReaderChrome: Equatable {
    var barsShown = false
    /// The bars cannot be hidden (VoiceOver): no line goes under them.
    var barsPinned = false
    var returnButtonShown = false
    /// While the bars stay (VoiceOver), from the bottom bar's top edge to the screen's
    /// bottom edge, in points; 0 otherwise. The bottom bar floats over the surface's view
    /// and leaves its safe area alone, so the surfaces keep text clear of it with this.
    var pinnedBottomInset: CGFloat = 0
    /// While the bars show (staying or not), from the bottom bar's top edge to the screen's
    /// bottom edge, in points; 0 while they are hidden. Text only behind it is not on screen
    /// for 回到朗读位置 and auto-follow (requests-6 decision 54, `ReadableBand`); the top
    /// bar is in the surfaces' own safe area.
    var bottomBarInset: CGFloat = 0
    /// A sheet that covers the reader is up (the contents, the appearance, Look Up, the
    /// player at its large height): the status bar's tap does nothing then (design.md §3).
    /// The compact player leaves the reader in use (decision 65), so it does not count.
    var sheetShown = false

    /// The footer's chapter title and page number are hidden: under bars that come and
    /// go, and under the button. Bars that stay leave it room above them.
    var hidesFooter: Bool { (barsShown && !barsPinned) || returnButtonShown }
}

/// When the reader's bars come without a tap asking for them.
enum ReaderControls {
    /// While the book has not opened because its first chapter waits for the book's text
    /// replacements (decision 121). A rule has no time limit, and one that never ends would
    /// leave only a spinner: the bars bring Close and the contents sheet, where the rule is
    /// turned off, changed or removed, which ends the wait.
    static func areOfferedWhileOpening(phase: ReaderModel.Phase, isApplyingReplacements: Bool) -> Bool {
        phase == .opening && isApplyingReplacements
    }
}
