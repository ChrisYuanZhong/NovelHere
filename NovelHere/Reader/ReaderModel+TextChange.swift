import BookLibrary
import CoreModel
import Foundation
import Listening
import ListeningCoordinator
import ListeningShared
import OSLog

// The book's shown text changing under the reader (decision 121): a text replacement was
// added, changed, removed, moved or turned off, or the library left one out that took too
// long. The stored text, the chapters and every stored place stay; the text on screen, its
// lines and every offset of it are another text's. The reader hears it from the library's
// change stream, whoever made the change, and lays out again in place.
extension ReaderModel {
    /// Follows `changes` (`BookLibrary.changes()`, taken before the first chapter is read, so
    /// no change falls between the read and the following) until the reader goes. Only a
    /// change of this book's shown text, or of every book's, concerns it: a change of the
    /// spoken text alone (`.rulesChanged`) shows nothing new.
    func followTextChanges(_ changes: AsyncStream<BookTextChange>) {
        textFollowing?.cancel()
        let bookID = bookID
        textFollowing = Task { [weak self] in
            for await change in changes {
                guard case .textChanged(let changed) = change, changed == nil || changed == bookID else { continue }
                guard let self else { return }
                bookTextChanged()
            }
        }
    }

    /// The book's shown text changed. What was read of it goes at once, so nothing more is
    /// set from the old text; then the reader is laid out again around its place, by one
    /// loop at a time: a change that comes while it runs makes it pass once more.
    func bookTextChanged() {
        texts.textChanged()
        refreshText()
    }

    /// A page of the old text came to rest after the surface was told of the new one (a
    /// finger's turn that held the new layout back): the reader is laid out around that
    /// page's place, a stored place, by one more pass.
    func surfaceRestedOnOldText(at stored: TextPosition) {
        oldTextRest = stored
        refreshText()
    }

    private func refreshText() {
        guard textRefresh == nil else {
            refreshesAgain = true
            return
        }
        textRefresh = Task { [weak self] in await self?.runTextRefresh() }
    }

    /// Returns once no change of the book's text is being laid out: what a play, or the
    /// place Play starts at, waits for, so it is found in the text the reader shows. Every
    /// pass is waited for, not only the one running at the call: the loop clears
    /// `textRefresh` as it ends, and a change that comes before the waiter runs again (two
    /// rules changed one after the other, a page of the old text come to rest) starts
    /// another, which the place would else be found across.
    func textShown() async {
        while let refresh = textRefresh { await refresh.value }
    }

    /// The loop. Each pass takes the reader's place in the stored text (the live place
    /// through the map of the chapter still displayed, which is the old text's), reads that
    /// chapter anew, takes the place again (it may have moved during the read; in another
    /// chapter now, or with the text changed once more, the pass starts over), and shows it
    /// where the new text has it: stored to shown with the new map. A book that has no place
    /// yet (still opening) has nothing to carry: it opens in the new text.
    private func runTextRefresh() async {
        defer { textRefresh = nil }
        repeat {
            refreshesAgain = false
            guard let from = oldTextRest ?? liveStoredPlace else { return }
            let map: OffsetMap
            do throws(BookTextError) {
                map = try await texts.offsets(chapter: from.chapterIndex)
            } catch {
                failed(error)
                return
            }
            guard !Task.isCancelled else { return }
            guard !refreshesAgain, let stored = oldTextRest ?? liveStoredPlace, stored.chapterIndex == from.chapterIndex
            else {
                refreshesAgain = true
                continue
            }
            showNewText(at: stored, map: map)
            await relistenAfterTextChange()
        } while refreshesAgain
    }

    /// The new text at the reader's place, as a change of font lays it out: around the place,
    /// the old text staying until the new one can be drawn, so an edit elsewhere in the
    /// chapter moves nothing on screen. What was an offset of the old text goes: the
    /// screen's span, the sentence Stop kept for Play, an armed reveal; the surface drops a
    /// search hit's mark, the menu and a scrub. The place is handed to the coordinator again
    /// (a stored place, as before; it holds for the new text too).
    private func showNewText(at stored: TextPosition, map: OffsetMap) {
        let shown = ReaderTextRemap.shown(stored, in: map)
        #if DEBUG
            Self.logger.info(
                "Book text changed: place \(stored.chapterIndex):\(stored.utf16Offset) stored, \(shown.utf16Offset) shown")
        #endif
        oldTextRest = nil
        disarmPlayerReveal(because: "the book's text changed")
        // The listening sentence in the place's chapter is where the new text has it before
        // the new lines are drawn; one in another chapter follows (`relistenAfterTextChange`).
        if let mark = listening, mark.chapterIndex == stored.chapterIndex { listening = mark.placed(in: map) }
        surface?.textChanged(at: shown)
        surface?.paintListening(listening)
        // After the surface: a scrub it ended came to rest in the old text first.
        setPlace(shown, stored: stored)
        visibleOffsets = nil
        stoppedSentence = nil
        textVersion += 1
        if let progress { app.services.coordinator.setReadingPlace(progress.place, bookID: bookID) }
    }

    /// The listening sentence after a change of the text: the paused sentence kept for a
    /// book not open for listening is found again at its stored start (the sentences may be
    /// cut otherwise), and the mark is placed in the new text and painted. Nothing is
    /// revealed and read-along stays as it is: the sentence did not move, its offsets did.
    private func relistenAfterTextChange() async {
        let kept = forgetStoredListening()
        if app.playing.book?.bookID != bookID, let start = kept.start {
            await markStoredListening(at: start, generation: kept.generation)
        }
        await deriveListening()
        surface?.paintListening(listening)
        updateListeningOnScreen()
    }
}
