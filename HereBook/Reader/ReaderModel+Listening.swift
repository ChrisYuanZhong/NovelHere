import CoreModel
import Foundation
import Listening
import ListeningCoordinator
import ListeningShared
import SwiftUI
import TTSPlanning

// Listening from the reader (PLAN 4.5, 6.11): the play button, 从这里朗读, the sentence
// highlight and the text following it, 回到朗读位置.
extension ReaderModel {
    /// The reader's book is being read aloud (or audio for it is on its way).
    var isPlayingHere: Bool {
        app.nowPlaying.book?.bookID == bookID && AppModel.isAudible(app.nowPlaying.state)
    }

    /// The user moved away from the sentence being read aloud.
    var showsReturnToListening: Bool {
        listening != nil && !isFollowing
    }

    /// Pauses this book, or starts it: where listening stopped when that sentence is on
    /// screen, else at the top line of the screen. When another book, or none, is open for
    /// listening, this one is opened first, at its own listening position.
    func playOrPause() async {
        if isPlayingHere {
            await app.services.coordinator.pause()
            return
        }
        let bookID = bookID
        await play { coordinator async throws(PlaybackError) in
            if coordinator.snapshot.book?.bookID != bookID {
                try await coordinator.open(bookID: bookID, at: .resume)
            }
            if !isOnScreen(coordinator.snapshot.sentence) {
                try await coordinator.seek(to: currentPosition)
            }
            try await coordinator.play()
        }
    }

    /// The sentence is in the chapter on screen and at least partly in view.
    private func isOnScreen(_ sentence: HighlightedSentence?) -> Bool {
        guard let sentence, sentence.chapterIndex == chapterIndex, loadingChapter == nil else { return false }
        return textView?.isShowing(NSRange(sentence.utf16Range), entirely: false) == true
    }

    /// 从这里朗读, the play button away from where listening stopped: the sentence that holds
    /// `position`, then play.
    func listen(from position: TextPosition) async {
        let bookID = bookID
        await play { coordinator async throws(PlaybackError) in
            if coordinator.snapshot.book?.bookID == bookID {
                try await coordinator.seek(to: position)
            } else {
                try await coordinator.open(bookID: bookID, at: .text(position))
            }
            try await coordinator.play()
        }
    }

    /// Runs the commands; the text follows what plays. A failure is shown with the shared
    /// wording (`PlaybackError.message`).
    private func play(_ commands: (PlaybackCoordinator) async throws(PlaybackError) -> Void) async {
        do throws(PlaybackError) {
            try await commands(app.services.coordinator)
            isFollowing = true
        } catch {
            playbackError = error
        }
    }

    // MARK: - Following

    /// The sentence being read aloud changed (`ListeningMark`): it is highlighted, and the
    /// text keeps it in view while following, into the next chapter too. Playback starting
    /// starts following; playback ending stops it.
    func listeningChanged(to mark: ListeningMark?) {
        let started = listening == nil && mark != nil
        listening = mark
        if mark == nil {
            isFollowing = false
        } else if started {
            isFollowing = true
        }
        if isFollowing, let mark { follow(mark) }
        paintListening()
    }

    /// 回到朗读位置.
    func returnToListening() {
        guard let listening else { return }
        isFollowing = true
        follow(listening)
    }

    func stopFollowing() {
        if listening != nil { isFollowing = false }
    }

    private func follow(_ mark: ListeningMark) {
        if let loadingChapter {
            if loadingChapter != mark.chapterIndex { load(chapter: mark.chapterIndex, at: .revealing(mark.range)) }
        } else if mark.chapterIndex != chapterIndex {
            load(chapter: mark.chapterIndex, at: .revealing(mark.range))
        } else {
            textView?.reveal(mark.range, animated: true)
        }
    }

    func paintListening() {
        let range = listening.flatMap { $0.chapterIndex == chapterIndex ? $0.range : nil }
        textView?.setListeningRange(range)
    }
}

extension ReaderModel: ReaderTextViewDelegate {
    func readerTextViewTapped(_ view: ReaderTextView) {
        withAnimation(.easeInOut(duration: 0.2)) { isChromeVisible.toggle() }
    }

    func readerTextView(_ view: ReaderTextView, sentenceAt utf16Offset: Int) -> NSRange? {
        guard let sentences, sentences.index == chapterIndex,
            let index = sentences.sentenceIndex(containing: utf16Offset)
        else { return nil }
        return NSRange(sentences.sentences[index].sentence.range)
    }

    func readerTextView(_ view: ReaderTextView, readFrom utf16Offset: Int) {
        let position = TextPosition(chapterIndex: chapterIndex, utf16Offset: utf16Offset)
        Task { await listen(from: position) }
    }

    func readerTextViewBeganDragging(_ view: ReaderTextView) {
        stopFollowing()
    }

    /// The text must not scroll away under the sentence menu, which stays where it came up.
    func readerTextViewBeganSelecting(_ view: ReaderTextView) {
        stopFollowing()
    }

    func readerTextViewEndedSelecting(_ view: ReaderTextView) {
        followAgainIfInView(view)
    }

    /// Saves the reading position, and follows again once the sentence being read aloud is
    /// wholly back in view.
    func readerTextView(_ view: ReaderTextView, settledAt topOffset: Int) {
        saveReadingPosition(top: topOffset)
        followAgainIfInView(view)
    }

    private func followAgainIfInView(_ view: ReaderTextView) {
        if let listening, !isFollowing, loadingChapter == nil, listening.chapterIndex == chapterIndex,
            view.isShowing(listening.range, entirely: true)
        {
            isFollowing = true
        }
    }
}
