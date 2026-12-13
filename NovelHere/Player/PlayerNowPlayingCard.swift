import Listening
import ListeningCoordinator
import SwiftUI

/// 听书's now-playing card: cover, book, chapter, progress in the chapter, play/pause and Stop
/// (decision 68); tapping it opens the full player. At accessibility text sizes the two
/// buttons sit in a row under the book, so the text keeps the card's width. A command that
/// failed is said under it.
struct PlayerNowPlayingCard: View {
    @Environment(AppModel.self) private var model
    /// The root's: the card's tap goes through its hand-off (`MiniPlayerExpansion.cardRequests`).
    @Environment(MiniPlayerExpansion.self) private var expansion: MiniPlayerExpansion?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let book: OpenBook

    var body: some View {
        let playing = model.playing
        let buttonsBelow = dynamicTypeSize.isAccessibilitySize
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    if let expansion { expansion.cardRequests += 1 } else { model.showFullPlayer() }
                } label: {
                    HStack(spacing: 12) {
                        BookCoverView(bookID: book.bookID, title: book.title, author: book.author, side: 64)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: book.title)
                                .font(.headline)
                            if let author = book.author, !author.isEmpty {
                                Text(verbatim: author)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            if let chapter = playing.chapterTitle, !chapter.isEmpty {
                                Text(verbatim: chapter)
                                    .font(.subheadline)
                            }
                            if let state = PlayerStateText.word(for: playing.state, waitingFor: playing.openBookWait) {
                                Text(verbatim: state)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text("Shows the player"))

                if !buttonsBelow { buttons }
            }
            if buttonsBelow {
                HStack(spacing: 24) { buttons }
            }
            PlayerChapterProgress()
            // Not beside the words of a wait above, as in the mini player (`shownError`).
            if let error = playing.shownError {
                Label(error.message, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var buttons: some View {
        PlayerPlayPauseButton(font: .title)
        PlayerStopButton(place: .listen, font: .title)
    }
}
