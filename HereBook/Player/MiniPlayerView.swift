import ListeningCoordinator
import SwiftUI

/// The mini player in the tab view's bottom accessory (PLAN 10), shown while the open book is
/// listened to (it has a listening position, or audio is on its way: decision 68).
/// Expanded above the tab bar it shows the cover, the book and, under it, the chapter (with
/// "On-device voice" or another state worth saying); inline beside the minimized tab bar,
/// only the book. Tapping it opens the full player, grown out of the accessory where
/// `MiniPlayerExpansion` can (decision 82); the buttons play and pause, and stop (Stop
/// Listening, decision 68: the accessory goes with the listening position).
struct MiniPlayerView: View {
    /// A picture of the accessory's content for the player's panel to fade out where the
    /// accessory stood, `isInline` as the accessory was: no measuring, nothing hidden.
    var picture: Picture?

    struct Picture {
        var isInline: Bool
    }

    @Environment(AppModel.self) private var model
    @Environment(MiniPlayerExpansion.self) private var expansion: MiniPlayerExpansion?
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        let playing = model.playing
        let isInline = picture?.isInline ?? (placement == .inline)
        HStack(spacing: 12) {
            Button {
                if let expansion {
                    expansion.isInline = isInline
                    expansion.requests += 1
                } else {
                    model.showFullPlayer()
                }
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
        // The accessory's whole size, its content centered as before: the frame the panel
        // grows out of.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The accessory has the system's fixed height: past this size the two lines no
        // longer fit in it (the full player has the text at any size).
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .opacity(picture == nil && expansion?.hidesContent == true ? 0 : 1)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            if picture == nil { expansion?.frame = frame }
        }
    }
}

/// The mini player's tap, for the root to grow the player's panel out of the accessory
/// (decision 82): where the accessory's content is, how it is placed, and whether it is
/// hidden while the panel draws a picture of it.
@MainActor
@Observable
final class MiniPlayerExpansion {
    /// The accessory's content in global coordinates; nil until laid out.
    var frame: CGRect?
    var isInline = false
    /// Counts the taps: each asks for the player.
    var requests = 0
    var hidesContent = false
}
