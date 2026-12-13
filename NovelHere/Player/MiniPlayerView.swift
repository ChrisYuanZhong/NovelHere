import ListeningCoordinator
import SwiftUI

/// The mini player in the tab view's bottom accessory (PLAN 10), shown while the open book is
/// listened to (it has a listening position, or audio is on its way: decision 68).
/// Expanded above the tab bar it shows the cover, the book and, under it, the chapter (with
/// "On-device voice" or another state worth saying), or why a play failed; inline beside
/// the minimized tab bar, only the book. Tapping it opens the full player, grown out of the accessory where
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
    /// The accessory is inline beside the minimized tab bar (`AccessoryMiniPlayer`); never
    /// before iOS 26.1, where the mini player is a bar above the tab bar.
    var isInlinePlacement = false

    /// The player's panel over the accessory's own content (not over the panel's picture).
    private var underPanel: PlayerPull? {
        guard picture == nil, let pull = expansion?.pull, pull.isActive else { return nil }
        return pull
    }

    var body: some View {
        let playing = model.playing
        let isInline = picture?.isInline ?? isInlinePlacement
        HStack(spacing: 12) {
            Button {
                if let expansion {
                    expansion.requests += 1
                } else {
                    model.showFullPlayer()
                }
            } label: {
                HStack(spacing: 10) {
                    if !isInline, let book = playing.book {
                        BookCoverView(bookID: book.bookID, title: book.title, author: book.author, side: 30)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: playing.book?.title ?? "")
                            .font(.subheadline.weight(.semibold))
                        if !isInline {
                            // A failed play (its Play button is here) says why in place of
                            // the chapter, as the full player says it under its controls.
                            // A play that waits for its chapter comes first: the failure
                            // of the play before it stays until this one succeeds
                            // (`shownError`). The wait's words stand alone: with the
                            // chapter after them the line has no room for it, and cut it
                            // to "·…".
                            if let wait = playing.waitWord {
                                Text(verbatim: wait)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else if let error = playing.shownError {
                                Label(error.message, systemImage: "exclamationmark.triangle")
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            } else if let subtitle = PlayerStateText.subtitle(state: playing.state, chapterTitle: playing.chapterTitle) {
                                Text(verbatim: subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("Shows the player"))
            // The text stops growing at xxLarge (below): at the accessibility sizes a touch
            // and hold shows it large, as the full player's header does.
            .accessibilityShowsLargeContentViewer {
                Text(verbatim: playing.book?.title ?? "")
            }

            PlayerPlayPauseButton(font: .body)
                .accessibilityShowsLargeContentViewer()
            PlayerStopButton(place: .miniPlayer, font: .body)
                .accessibilityShowsLargeContentViewer()
        }
        .padding(.horizontal, isInline ? 8 : 16)
        // The accessory's whole size, its content centered as before: the frame the panel
        // grows out of.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The accessory has the system's fixed height: past this size the two lines no
        // longer fit in it (the full player has the text at any size).
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .modifier(UnderPanelOpacity(
            top: underPanel?.top ?? 0, geometry: underPanel?.geometry,
            hides: picture == nil && expansion?.hidesContent == true))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            if picture == nil { expansion?.frame = frame }
        }
        // As it is placed now, for a close's picture of it too (the player opens from the
        // Listen tab's card and the Home Screen as well as from here).
        .onChange(of: isInlinePlacement, initial: true) {
            if picture == nil { expansion?.isInline = isInlinePlacement }
        }
    }
}

/// The mini player in the tab view's bottom accessory, told how the accessory is placed.
@available(iOS 26.1, *)
struct AccessoryMiniPlayer: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        MiniPlayerView(isInlinePlacement: placement == .inline)
    }
}

/// The mini player's tap, for the root to grow the player's panel out of the accessory
/// (decision 82): where the accessory's content is, how it is placed, the panel grown out of
/// it, and whether its content is hidden while a sheet swiped down uncovers it.
@MainActor
@Observable
final class MiniPlayerExpansion {
    /// The accessory's content in global coordinates; nil until laid out.
    var frame: CGRect?
    /// The accessory is inline, beside the minimized tab bar.
    var isInline = false
    /// Counts the taps: each asks for the player.
    var requests = 0
    /// Counts the Listen tab's card's taps: each asks for the player the system's way, through
    /// the root's hand-off (`PlayerSheetHandOff.playerAsked`), so one made while the panel
    /// shows never slides a sheet over it.
    var cardRequests = 0
    /// The player's panel, over the accessory: its content fades under the panel's glass as
    /// the panel's picture of it fades above (`UnderPanelOpacity`).
    let pull = PlayerPull()
    /// A sheet swiped down uncovers the accessory: its content waits for the panel to land.
    var hidesContent = false
}

/// The accessory's content under the player's panel: it comes in under the panel's glass as
/// the panel's picture of it fades out above, at every frame of the panel's top, so the
/// panel's glass and then the sheet's show the same content behind them (a compact sheet
/// shows the mini player through its glass: with the content hidden under the panel, it
/// appeared as the sheet took the panel's place). Without a panel, shown unless `hides`.
@Animatable
private struct UnderPanelOpacity: ViewModifier {
    var top: CGFloat
    let geometry: PlayerPullGeometry?
    let hides: Bool

    func body(content: Content) -> some View {
        content.opacity(opacity)
    }

    private var opacity: Double {
        if let geometry { return Double(1 - geometry.iconOpacity(top: top)) }
        return hides ? 0 : 1
    }
}
