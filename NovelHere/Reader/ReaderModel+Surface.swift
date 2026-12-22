import CoreModel
import Listening
import QuartzCore
import SwiftUI
import UIKit

// What the surface (the pages, or the scrolling text) reports to the reader: taps, fingers,
// moves, what is on screen, selections and the sentence menu's actions (PLAN 4.5 selection).
extension ReaderModel {
    /// A tap that turned no page and closed no menu shows or hides the controls; not while
    /// a finger scrubs or pulls the player (a second finger's tap must not hide the bar it
    /// holds).
    func surfaceTapped() {
        guard !isBarHeld else { return }
        if !isChromeVisible { controlsWillShow() }
        withAnimation(.readerBars) { isChromeVisible.toggle() }
    }

    /// A hardware keyboard's arrow key (`ReaderKeyboardShortcuts`): a page turned, or a
    /// screen's worth scrolled (`ReaderSurface.keyboardMove`). Not while a finger scrubs or
    /// pulls the player.
    func keyboardMove(forward: Bool) {
        guard !isBarHeld else { return }
        surface?.keyboardMove(forward: forward)
    }

    /// Fingers came down on the reading surface, or lifted (`SurfaceTouchRecognizer`):
    /// read-along waits while any is down, and for a second after the last lift; a finger
    /// resting or a tap changes no mode.
    func surfaceTouches(began: Int, ended: Int) {
        let now = CACurrentMediaTime()
        if began > 0 { touch.began(count: began, at: now) }
        if ended > 0 { touch.ended(count: ended, at: now) }
    }

    /// The user started moving the text (dragging or scrolling it, turning a page by finger,
    /// tap or VoiceOver, VoiceOver's scroll, the status bar's tap): read-along detaches until
    /// the move's rest decides (decision 73) and waits a second from now.
    func surfaceBeganMoving() {
        userMovedText("move")
    }

    /// A move of the user's came to its end without a finger (a fling's momentum, the
    /// animation of a page the finger turned): it counts as a touch now.
    func surfaceEndedMoving() {
        noteSurfaceActivity()
    }

    /// The text on screen moved (a scroll frame, a page shown): 回到朗读位置 shows or goes as
    /// the listening sentence leaves the screen or comes back (decision 47).
    func surfaceVisibleTextChanged() {
        updateListeningOnScreen()
    }

    /// A long-press selected text and its menu comes up: read-along leaves the text alone
    /// while the menu is up (`ReaderSurface.isMenuUp`).
    func surfaceBeganSelecting() {
        noteSurfaceActivity()
    }

    /// The sentence menu went, over the same text it came up over: a touch now.
    func surfaceEndedSelecting() {
        noteSurfaceActivity()
    }

    /// A surface's text came to rest, moved by the user or not: the place is saved,
    /// 回到朗读位置 follows what is on screen, VoiceOver's "Position in Chapter" reads the new
    /// place, and the rest of the user's move decides whether read-along follows again: with
    /// the listening sentence on screen it does (requests-11 decision 73,
    /// `textRestedAfterMove`).
    ///
    /// `place` and `visible` are offsets of the chapter the surface displays, and `offsets`
    /// is that chapter's map (`ReaderChapter.map`, decision 121): the surface reports its
    /// place together with the map of the text it is a place of.
    func surfaceSettled(at place: TextPosition, title: String, visible: ClosedRange<Int>, offsets: OffsetMap?) {
        settled(at: place, title: title, visible: visible, offsets: offsets)
        updateListeningOnScreen()
        textRestedAfterMove()
        surfaceSpanChanged(surface?.scrubSpan())
    }

    /// The sentence menu's action on the selection it was made for, in the chapter it was
    /// made over: a place handed on (Read from Here, a bookmark) is the selection's start in
    /// the stored text, through that very chapter's map (decision 121), whatever the book's
    /// text is by now.
    func perform(_ action: SentenceAction, on selection: ReaderSelection, in chapter: ReaderChapter) {
        let start = ReaderTextRemap.stored(selection.start, in: chapter.map)
        switch action {
        case .readFromHere:
            Task { await listen(from: start) }
        case .copy:
            // A selection with no text (a picture alone) leaves the clipboard as it is: the
            // menu does not offer Copy for one, but VoiceOver's actions do.
            if let text = selection.text(in: chapter) {
                UIPasteboard.general.string = text
                AccessibilityNotification.Announcement(String(
                    localized: "Copied", comment: "VoiceOver announcement when a sentence of the book was copied.")).post()
            }
        case .bookmark:
            Task {
                guard await addBookmark(at: start) else { return }
                AccessibilityNotification.Announcement(String(
                    localized: "Bookmark added", comment: "VoiceOver announcement when a sentence of the book was bookmarked.")).post()
            }
        case .lookUp:
            if let text = selection.text(in: chapter) { lookUpTerm = LookUpTerm(text: text) }
        }
    }
}

extension Animation {
    /// The reader's bars showing or hiding, in the time the system's own bars take
    /// (`UINavigationController.hideShowBarDuration`).
    static var readerBars: Animation { .easeInOut(duration: UINavigationController.hideShowBarDuration) }
}
