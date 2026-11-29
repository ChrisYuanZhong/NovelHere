import Listening
import ListeningCoordinator
import SwiftUI

/// 听书's now-playing card: cover, book, chapter, progress in the chapter and play/pause;
/// tapping it opens the full player. A command that failed is said under it.
struct PlayerNowPlayingCard: View {
    @Environment(AppModel.self) private var model
    let book: OpenBook

    var body: some View {
        let snapshot = model.nowPlaying
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    model.showFullPlayer()
                } label: {
                    HStack(spacing: 12) {
                        BookCoverView(bookID: book.bookID, side: 64)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: book.title)
                                .font(.headline)
                            if let author = book.author, !author.isEmpty {
                                Text(verbatim: author)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            if let chapter = snapshot.chapterTitle, !chapter.isEmpty {
                                Text(verbatim: chapter)
                                    .font(.subheadline)
                            }
                            if let state = PlayerStateText.word(for: snapshot.state) {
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

                PlayerPlayPauseButton(font: .title)
            }
            PlayerChapterProgress(snapshot: snapshot)
            if let error = snapshot.lastError {
                Label(error.message, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 4)
    }
}
