import ListeningCoordinator
import SwiftUI

/// The mini player in the tab view's bottom accessory (PLAN 10), shown while the open book is
/// listened to (it has a listening position, or audio is on its way: decision 68).
/// Expanded above the tab bar it shows the cover, the book and, under it, the chapter (with
/// "On-device voice" or another state worth saying); inline beside the minimized tab bar,
/// only the book. Tapping it opens the full player; the buttons play and pause, and stop
/// (Stop Listening, decision 68: the accessory goes with the listening position).
struct MiniPlayerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        let playing = model.playing
        let isInline = placement == .inline
        HStack(spacing: 12) {
            Button {
                model.showFullPlayer()
            } label: {
                HStack(spacing: 10) {
                    if !isInline, let book = playing.book {
                        BookCoverView(bookID: book.bookID, side: 30)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: playing.book?.title ?? "")
                            .font(.subheadline.weight(.semibold))
                        if !isInline, let subtitle = PlayerStateText.subtitle(state: playing.state, chapterTitle: playing.chapterTitle) {
                            Text(verbatim: subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("Shows the player"))

            PlayerPlayPauseButton(font: .body)
            PlayerStopButton(place: .miniPlayer, font: .body)
        }
        .padding(.horizontal, isInline ? 8 : 16)
        // The accessory has the system's fixed height: past this size the two lines no
        // longer fit in it (the full player has the text at any size).
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}
