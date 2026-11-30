import CoreModel
import Listening
import SwiftUI
import UIKit

// What the surface (the pages, or the scrolling text) reports to the reader: taps, moves,
// selections and the sentence menu's actions (PLAN 4.5 selection).
extension ReaderModel {
    /// A tap that turned no page and closed no menu shows or hides the controls; not while
    /// a finger scrubs (a second finger's tap must not hide the bar it holds).
    func surfaceTapped() {
        guard !isScrubbing else { return }
        if !isChromeVisible { controlsWillShow() }
        withAnimation(.easeInOut(duration: 0.2)) { isChromeVisible.toggle() }
    }

    /// The user started moving the text (dragging or scrolling it, turning a page): it no longer
    /// follows the voice until the sentence read aloud is back in view.
    func surfaceBeganMoving() {
        stopFollowing()
    }

    /// A long-press selected text and its menu comes up: the text holds still under it.
    func surfaceBeganSelecting() {
        stopFollowing()
    }

    /// The sentence menu went, over the same text it came up over.
    func surfaceEndedSelecting() {
        followAgainIfShown()
    }

    /// A surface's text came to rest, moved by the user or not: the place is saved, the
    /// text follows the voice again once the sentence read aloud is back in view, and
    /// VoiceOver's "Position in Chapter" reads the new place.
    func surfaceSettled(at place: TextPosition, title: String, visible: ClosedRange<Int>) {
        settled(at: place, title: title, visible: visible)
        followAgainIfShown()
        surfaceSpanChanged(surface?.scrubSpan())
    }

    /// The sentence menu's action on the selection it was made for, in the chapter it was
    /// made over.
    func perform(_ action: SentenceAction, on selection: ReaderSelection, in chapter: ReaderChapter) {
        switch action {
        case .readFromHere:
            Task { await listen(from: selection.start) }
        case .copy:
            UIPasteboard.general.string = selection.text(in: chapter)
        case .bookmark:
            let services = app.services
            let bookID = bookID
            Task { _ = try? await services.addBookmark(at: selection.start, bookID: bookID) }
        case .lookUp:
            if let text = selection.text(in: chapter) { lookUpTerm = LookUpTerm(text: text) }
        }
    }
}
