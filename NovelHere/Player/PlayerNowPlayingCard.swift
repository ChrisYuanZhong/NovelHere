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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                        // The shelf's box, so the cover starts at the card's margin like all below it
                        // (a square one stands a tall cover in its middle).
                        BookCoverView(
                            bookID: book.bookID, title: book.title, author: book.author, size: BookRow.coverSize)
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
                            if let state = playing.stateWord {
                                Text(verbatim: state)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .transition(.playerFade)
                            }
                        }
                        // In full at accessibility sizes, where two lines hold a few words.
                        .lineLimit(buttonsBelow ? nil : 2)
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
                FailureLabel(text: error.message)
                    .font(.footnote)
                    .transition(.playerFade)
            }
        }
        .animation(reduceMotion ? nil : .default, value: playing.stateWord)
        .animation(reduceMotion ? nil : .default, value: playing.shownError?.message)
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var buttons: some View {
        PlayerPlayPauseButton(font: .title)
        PlayerStopButton(place: .listen, font: .title)
    }
}
