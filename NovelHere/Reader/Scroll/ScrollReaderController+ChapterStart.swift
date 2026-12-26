import CoreModel
import ListeningContracts
import OSLog
import UIKit

// The status bar's tap in Scroll and Scroll (Infinite) (design.md §3; the owner: "tapping
// the dynamic island area … should scroll up to the start of the chapter. Make sure not to
// scroll up to the beginning of the entire book in infinite scroll mode."): the text goes to
// the place's chapter's start, animated like the system's scroll to top, with the first line
// at the band's top, clear of the Dynamic Island. A long TXT chapter's parts go to its
// heading; text without a heading goes to the start of the current part
// (`ScrollChapterStart`), never the book's start.
//
// It never scrolls down: with the start at or below the reading top (a reading top in the
// chapter's lead, or in the previous chapter's tail where the place is already this
// chapter's start), nothing happens, and so a second tap does nothing. Not while the bars
// are hidden (the status bar is too, and the system sends no tap then), while a sheet is up,
// while a finger scrubs, or while a chapter is on its way. It counts as the user's own
// scroll: read-along detaches until its rest decides (requests-10 decision 64, requests-11
// decision 73), and 回到朗读位置 appears once the listening sentence leaves the screen
// (decision 47). No haptic (design.md §4.2).
extension ScrollReaderController {
    func scrollToChapterStart() {
        guard chrome.barsShown, !chrome.sheetShown, !isScrubbing, target == nil, stripLayout == layoutCount,
            let geometry, let chapter = placeChapter
        else {
            Self.logger.info(
                "Status bar tap: ignored (bars \(self.chrome.barsShown), sheet \(self.chrome.sheetShown), scrubbing \(self.isScrubbing), waiting \(self.target != nil || self.stripLayout != self.layoutCount))"
            )
            return
        }
        if let navigation = reader.pdfNavigation,
           let entry = navigation.entry(at: reader.currentStoredPosition) {
            reader.jump(to: entry.position, isStored: true, mark: nil, keepControls: true)
            return
        }
        refreshJoins()
        let start = ScrollChapterStart.chapter(of: chapter, joins: joins, toc: reader.book?.toc ?? [])
        guard let offset = geometry.chapterStartTarget(of: start, in: strip, columns: blockColumns) else {
            // The start is above the strip, or its column does not reach it yet: shown as the
            // contents show a chapter, the bars staying.
            Self.logger.info("Status bar tap: chapter \(chapter) → \(start), jump")
            beginOwnMove()
            let position = TextPosition(chapterIndex: start)
            anchor = position
            keepsAnchor = true
            keptJump = true
            go(to: Target(position: position, kind: .jump))
            return
        }
        let current = scrollView.contentOffset.y
        guard offset < current - 0.5 else {
            Self.logger.info("Status bar tap: chapter \(chapter) → \(start), already at its start")
            return
        }
        Self.logger.info("Status bar tap: chapter \(chapter) → \(start), scroll \(Int(current - offset)) pt up")
        beginOwnMove()
        animateToStart(of: start, at: offset, in: geometry)
    }

    /// The tap's move is the user's own: the place is live after it, the menu goes, our own
    /// animation and any momentum stop, and read-along detaches until the rest decides.
    private func beginOwnMove() {
        keepsAnchor = false
        closeMenu()
        stopOwnScrollAnimation()
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        reader.surfaceBeganMoving()
    }

    /// Animated as the system's scroll to top; more than two screens away, it first goes to
    /// a screen below the start at once and animates the last screen (the start is worked
    /// out again, since chapters joined above on the way move it). At once under Reduce
    /// Motion. The animation's end settles: one save.
    private func animateToStart(of chapter: Int, at offset: CGFloat, in geometry: ScrollGeometry) {
        guard !UIAccessibility.isReduceMotionEnabled, view.window != nil else {
            setOffset(offset)
            settle()
            return
        }
        var offset = offset
        if scrollView.contentOffset.y - offset > 2 * geometry.screen {
            setOffset(offset + geometry.screen)
            guard let again = self.geometry?.chapterStartTarget(of: chapter, in: strip, columns: blockColumns) else {
                settle()
                return
            }
            offset = again
        }
        isAnimatingToStart = true
        scrollView.setContentOffset(CGPoint(x: 0, y: offset), animated: true)
    }
}
