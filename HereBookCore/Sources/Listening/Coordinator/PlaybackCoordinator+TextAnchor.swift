import CoreModel
import Foundation
import ListeningShared
import TTSPlanning

/// The stored place of the playhead that a change of the book's text replacements could not
/// put it back on exactly (decision 121, `PlaybackCoordinator.heldTextAnchor`).
///
/// The playhead is a sentence of the SHOWN text, and a text replacement can take the text
/// under it away: delete the sentence, empty the chapter, join it to the sentence before.
/// The playhead then stands on the nearest sentence left (`PlaybackCoordinator
/// .shownTextChanged`), whose own stored start is another place. Were that the place from
/// then on, a rule tried and taken back would have moved the listening position for good,
/// and a pause would write the moved place over the stored one. So the place is kept here
/// for as long as the playhead stands where the change put it: it is what a later change of
/// the text starts from, which brings the playhead back when the rule goes, and what is
/// written and handed out as the listening position meanwhile (`storedPosition(at:)`).
/// Listening on from there (`reach`) or any move of the listener's ends it: the place is
/// then the playhead's own again.
struct HeldTextAnchor: Equatable {
    /// The listening position as it would be stored: in the stored text, with the chapter's
    /// text hash.
    var position: StoredListeningPosition
    /// The playhead it stands for. Once the playhead is another, it counts no more.
    var playhead: SentencePosition
    /// False when the chapter could not be read again at the change: `playhead` still counts
    /// in the sentences from before it, and is put on the sentence that holds `position`
    /// when the chapter is next read (`placeTextAnchor(in:)`), before any index of it is
    /// used.
    var isPlaced: Bool
}

extension PlaybackCoordinator {
    /// `heldTextAnchor` while it counts: the playhead is still the one it stands for.
    var textAnchor: HeldTextAnchor? {
        guard let held = heldTextAnchor, held.playhead == playhead else { return nil }
        return held
    }

    /// `textAnchor` of a playhead that still counts in sentences no longer held
    /// (`HeldTextAnchor.isPlaced`).
    var unplacedTextAnchor: HeldTextAnchor? {
        guard let held = textAnchor, !held.isPlaced else { return nil }
        return held
    }

    /// The listening position `sentence` stands for, in the stored text: its own start
    /// (`BookSession.storedPosition(of:)`), or for a playhead a change of the text
    /// replacements could not put back exactly, the place it was at (`HeldTextAnchor`,
    /// decision 121). Everything written as, or compared with, the listening position goes
    /// through this, so a rule that takes the text under the playhead away never moves what
    /// is stored. Nil when neither is known (the chapter is not loaded).
    func storedPosition(at sentence: SentencePosition) -> StoredListeningPosition? {
        if let held = textAnchor, held.playhead == sentence { return held.position }
        return book?.storedPosition(of: sentence)
    }

    /// After the playhead was put on `landing` for the stored place `anchor`: the place is
    /// kept when `landing` does not start there (its text is gone, or begins elsewhere now),
    /// and let go when it does, or when there was none.
    func keepTextAnchor(_ anchor: StoredListeningPosition?, at landing: SentencePosition) {
        guard let anchor, book?.storedPosition(of: landing)?.position != anchor.position else {
            heldTextAnchor = nil
            return
        }
        heldTextAnchor = HeldTextAnchor(position: anchor, playhead: landing, isPlaced: true)
    }

    /// The playhead's chapter was just read (`loadChapter`): a playhead that still counted in
    /// the sentences from before a change of the text (`HeldTextAnchor.isPlaced`, a chapter
    /// that could not be read then) is put on the sentence that holds its stored place, and
    /// assembly starts there. Nothing is queued in that state (the change dropped the queue,
    /// and nothing is queued from a chapter before it is read), so nothing plays twice.
    func placeTextAnchor(in chapter: PreparedChapter) {
        guard let held = unplacedTextAnchor, chapter.index == playhead.chapterIndex else { return }
        let index = chapter.sentenceIndex(containingStored: held.position.position.utf16Offset) ?? 0
        let landing = SentencePosition(chapterIndex: chapter.index, sentenceIndex: index)
        resetPlayback(at: landing)
        keepTextAnchor(held.position, at: landing)
    }

    /// Reads the playhead's chapter when the playhead still counts in sentences no longer
    /// held, so that it is placed (`placeTextAnchor(in:)`) before a command counts from it.
    /// A chapter that still cannot be read leaves it as it is.
    func placeTextAnchorIfNeeded() async {
        guard unplacedTextAnchor != nil else { return }
        _ = await preparedChapter(playhead.chapterIndex)
    }
}
