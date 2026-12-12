import BookLibrary
import CoreModel
import OSLog
import UIKit

// The book's shown text changing under the scrolling text (`ReaderSurface.textChanged`,
// decision 121): a text replacement was added, changed, removed, moved or turned off.
//
// Most such changes touch nothing on screen: the rule matches in other chapters, or nowhere.
// The owner's rule is that the text then stands still, to the point. So the strip's chapters
// are first read again (off the main actor, as every chapter is), the place's chapter first:
//
// - every one of them is set exactly as it is drawn (`ReaderChapter.isSetLike`): the strip
//   stays as it is, each chapter only taking the new read's map and text version
//   (`ScrollChapter.renew`). Nothing is laid out, drawn or moved;
// - one of them is another text: the strip is laid out anew around the place, as after a
//   change of font (never only recolored: the lines are other lines), the old strip staying
//   on screen until the place's chapter comes. The place's line then stands at the screen y
//   it stood at (`Target.lineY`), not snapped to the band's top, so a replacement elsewhere
//   in the chapter still moves nothing the reader looks at.
//
// While the chapters are read (`textCheck`) the strip is the text of before and the place
// (`anchor`) the new text's already, as it is while a new layout's strip is awaited: no rest
// is reported and the window does not change (`settle`, `applyWindow`).
extension ScrollReaderController {
    /// The strip's chapters being read again after a change of the book's text.
    struct TextCheck {
        /// Which check this is (`textCheckCount`): a read for an older one is dropped.
        var id = 0
        /// Where the new text goes if the strip must be laid out anew: the reader's place in
        /// the new text, as a jump or a layout shows it, its line at the screen y it has.
        let target: Target
        /// The place was kept (a jump's or a layout's) before the text changed; else it is
        /// the line under the reading top again once the strip is known to stand.
        let wasKept: Bool
        var task: Task<Void, Never>?
    }

    /// What a chapter of the strip, read again, says about the strip.
    enum TextCheckStep: Equatable {
        /// Set as it is drawn, or no longer in the strip: the strip may stand.
        case stands
        /// Another text: the strip is laid out anew.
        case changed
    }

    /// The new text around `place`: the strip stays when none of its chapters changed, else
    /// it is laid out anew with the place's line where it stands (see above). A scrub ends
    /// first, saved where it is in the text it was made in; a fling, our own animation and a
    /// glide stop; the menu, a search hit's mark and a chapter on its way (its target's
    /// offsets were the old text's) go. The old strip's rests are not reported from here on
    /// until the strip is known to stand, or the new one is shown.
    func textChanged(at place: TextPosition) {
        interruptScrub()
        stopMomentum()
        stopOwnScrollAnimation()
        closeMenu()
        pendingMark = nil
        unmarking?.cancel()
        unmarking = nil
        if let shown = flashing {
            flashing = nil
            redraw([shown])
        }
        // The strip shows the text of before, whole and at rest: its lines can be measured
        // and kept. A change that comes while an earlier one is still being read for has the
        // place in that one's text already (kept since, unless a jump moved it or a finger
        // the text): what the earlier one measured in the strip on screen still holds.
        let earlier = endTextCheck()
        let stands = stripLayout == layoutCount && target == nil && !strip.blocks.isEmpty
        let moved = earlier.map { anchor != $0.target.position } ?? false
        let wasKept = earlier.map { keepsAnchor && ($0.wasKept || moved) } ?? keepsAnchor
        let lineY: CGFloat?
        if let earlier, keepsAnchor {
            lineY = moved ? nil : earlier.target.lineY
        } else if stands {
            lineY = self.place.flatMap { old in
                geometry?.lineY(of: old, in: strip, columns: blockColumns, offset: scrollView.contentOffset.y)
            }
        } else {
            lineY = target?.lineY
        }
        let isJump = keepsAnchor && keptJump
        anchor = place
        keepsAnchor = true
        keptJump = isJump
        // A place not kept as a jump's stays none for Play, also before any text is shown
        // (decision 118, `TargetKind.relayout`).
        let kind: TargetKind = isJump ? .jump : .relayout(keptJump: false, isShowingText: !strip.blocks.isEmpty)
        let new = Target(position: place, kind: kind, lineY: lineY)
        guard stands, style != nil else {
            target = new
            layOutAgain(keepingColumns: false)
            return
        }
        textCheck = TextCheck(target: new, wasKept: wasKept)
        startTextCheck()
    }

    /// Reads the strip's chapters again in the current style, the place's first (a change
    /// there is the likeliest, and seen soonest), and decides as each comes
    /// (`TextCheckStep`). Started again when the style changes to other colors (`recolor`):
    /// the chapters are then read in those.
    func startTextCheck() {
        guard var check = textCheck, let style else { return }
        check.task?.cancel()
        textCheckCount += 1
        let id = textCheckCount
        check.id = id
        let texts = reader.texts
        let place = check.target.position.chapterIndex
        let indices = strip.blocks.map(\.chapter).sorted { abs($0 - place) < abs($1 - place) }
        check.task = Task { [weak self] in
            var read: [Int: ReaderChapter] = [:]
            for index in indices {
                // Nil (the text changed once more, or the style) and a chapter that cannot
                // be read are no ground to keep the strip: the layout shows what comes.
                let chapter = try? await texts.chapter(index, style: style)
                guard let self, textCheck?.id == id else { return }
                guard let chapter, textCheckStep(for: chapter) == .stands else {
                    layOutNewText()
                    return
                }
                read[index] = chapter
            }
            self?.keepStrip(with: read, check: id)
        }
        textCheck = check
    }

    /// What `chapter`, read again, says about the block that draws it.
    private func textCheckStep(for chapter: ReaderChapter) -> TextCheckStep {
        Self.textCheckStep(drawn: blocks[chapter.index]?.chapter, read: chapter)
    }

    /// The strip stands for a chapter no block draws any more (released meanwhile), and for
    /// one set as it is drawn; it does not for another text.
    static func textCheckStep(drawn: ReaderChapter?, read: ReaderChapter) -> TextCheckStep {
        guard let drawn else { return .stands }
        return drawn.isSetLike(read) ? .stands : .changed
    }

    /// Ends the check, if one runs, and gives it back; nothing is laid out or reported.
    @discardableResult
    func endTextCheck() -> TextCheck? {
        guard let check = textCheck else { return nil }
        check.task?.cancel()
        textCheck = nil
        return check
    }

    /// A chapter of the strip is another text now: the strip is laid out anew around the
    /// place. A jump made meanwhile moved the place (it was given in the new text): the
    /// layout goes around the jump's place, or leaves the target of one still on its way.
    private func layOutNewText() {
        guard let check = endTextCheck() else { return }
        #if DEBUG
            Self.logger.info("Book text changed: the strip's text is another, laid out anew")
        #endif
        if target == nil {
            if keepsAnchor, let anchor, anchor != check.target.position {
                target = Target(position: anchor, kind: keptJump ? .jump : .layout)
            } else {
                target = check.target
            }
        }
        layOutAgain(keepingColumns: false)
    }

    /// No chapter of the strip changed: each takes the new read's map and text version, and
    /// the strip, its lines and the offset stay as they are. Chapters made ready beside the
    /// strip from the text of before go (the window reads them again), and the place is the
    /// line under the reading top again unless it was kept, or a jump was made meanwhile.
    /// The rest is reported now, with the new text's maps.
    private func keepStrip(with read: [Int: ReaderChapter], check id: Int) {
        guard let check = textCheck, check.id == id else { return }
        let version = reader.texts.textVersion
        var seen: Set<ObjectIdentifier> = []
        let held = (Array(blocks.values) + Array(chapters.values)).filter { seen.insert(ObjectIdentifier($0)).inserted }
        // A block of the text of before that was not read again (none is expected: the
        // window does not change meanwhile) cannot be kept.
        let unread = held.contains { chapter in
            chapter.chapter.textVersion < version && blocks[chapter.index] === chapter
                && !(read[chapter.index].map { chapter.chapter.isSetLike($0) } ?? false)
        }
        guard !unread else {
            layOutNewText()
            return
        }
        textCheck = nil
        for chapter in held where chapter.chapter.textVersion < version {
            if let current = read[chapter.index], chapter.renew(with: current) { continue }
            chapter.cancel()
            if chapters[chapter.index] === chapter { chapters[chapter.index] = nil }
        }
        #if DEBUG
            Self.logger.info("Book text changed: the strip's \(self.blocks.count) chapters stand, nothing laid out")
        #endif
        if !check.wasKept, keepsAnchor, anchor == check.target.position { keepsAnchor = false }
        // A jump on its way shows itself; a finger or our own move reports its own rest.
        guard target == nil, isAtRest else { return }
        settle()
    }

    /// An offset on the pixel grid: one found from a screen y (`Target.lineY`) keeps the
    /// fraction of a point the text rested at.
    func onPixels(_ offset: CGFloat) -> CGFloat {
        let scale = max(scrollView.traitCollection.displayScale, 1)
        return (offset * scale).rounded() / scale
    }
}
