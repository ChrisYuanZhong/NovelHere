import Foundation

// The one active listening progress (decision 91). Every book keeps its own listening
// position (PLAN 6.11), but only one book's listening is the one listened to: the Continue
// actions, the reader's Play and Stop in any book, the lock screen and a relaunch all go back
// to it. Opening or reading another book never changes it.
//
// - It starts when audio of the open book starts (`resumeAudio`), or when its listening
//   position is chosen or moved (an open at a chosen place, a seek): `submitPosition`.
// - It ends with the app's Stop of that book, the end of the book, or the book deleted;
//   another book becoming the active one replaces it (从这里朗读, Play Book, a chapter).
// - A pause, the remote stop, Audiobook Stop, the sleep timer and interruptions keep it.
//
// Kept here and written through the position writer (`activeListening`), which a relaunch
// reads before it reopens the book (`NovelHereServices.launch`).
extension PlaybackCoordinator {
    /// The open book's listening is the active listening progress.
    var isOpenBookActive: Bool {
        guard let bookID = book?.bookID else { return false }
        return bookID == activeBookID
    }

    /// The open book becomes the active listening progress; written when that changes.
    func activateOpenBook() {
        guard let bookID = book?.bookID, activeBookID != bookID else { return }
        activeBookID = bookID
        positionWriter.setActive(bookID: bookID)
    }

    /// `bookID`'s listening is no longer the active listening progress (its Stop, its end,
    /// the book gone): there is none until a book is listened to again.
    func endActiveProgress(of bookID: String) {
        guard activeBookID == bookID else { return }
        activeBookID = nil
        positionWriter.setActive(bookID: nil)
    }
}
