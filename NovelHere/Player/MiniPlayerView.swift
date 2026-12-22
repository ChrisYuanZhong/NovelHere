import ListeningCoordinator
import SwiftUI

/// The mini player in the tab view's bottom accessory (PLAN 10), shown while the open book is
/// listened to (it has a listening position, or audio is on its way: decision 68).
/// Expanded above the tab bar it shows the cover, the book and, under it, the chapter (with
/// "On-device voice" or another state worth saying), or why a play failed; inline beside
/// the minimized tab bar, only the book. Tapping it opens the full player, grown out of the
/// accessory where `MiniPlayerExpansion` can (decision 82), and a swipe up on it pulls the
/// player up under the finger, as one on the reader's bar does; the buttons play and pause,
/// and stop (Stop Listening, decision 68: the accessory goes with the listening position).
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
    @GestureState private var isTouching = false
    @State private var drag = PullDrag()
    /// The touch pulled the player, or asked for it where nothing can be pulled; until a
    /// moment after its lift.
    @State private var hasPulled = false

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
                // The lift that ended a pull back over the button is no tap.
                guard !hasPulled else { return }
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
                                FailureLabel(text: error.message)
                                    .font(.caption)
                            } else if let subtitle = PlayerStateText.subtitle(
                                word: playing.stateWord, chapterTitle: playing.chapterTitle) {
                                Text(verbatim: subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .contentTransition(.opacity)
                                    .animation(.default, value: playing.stateWord)
                            }
                        }
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .simultaneousGesture(pullUp, isEnabled: picture == nil && expansion != nil)
            // A touch the system took back ends no drag: the pull is let go where it is.
            .onChange(of: isTouching) { _, touching in
                if !touching { pullEnded(velocity: 0) }
            }
            .onDisappear { pullEnded(velocity: 0) }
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

    // MARK: - The swipe up

    /// A drag that leaves mainly up, past the reader's bar's slop, pulls the player up out of
    /// the accessory (`MiniPlayerExpansion.pullBegan`); any other is left alone.
    private var pullUp: some Gesture {
        DragGesture(minimumDistance: ScrubGesture.slop, coordinateSpace: .global)
            .updating($isTouching) { _, touching, _ in touching = true }
            .onChanged { value in
                drag.velocity.add(y: value.location.y, at: value.time.timeIntervalSinceReferenceDate)
                let dy = value.translation.height
                if let origin = drag.origin {
                    expansion?.pull.move(to: origin + dy)
                } else if !drag.isDecided {
                    drag.isDecided = true
                    guard dy < 0, abs(dy) > abs(value.translation.width), let expansion, let top = expansion.frame?.minY
                    else { return }
                    hasPulled = true
                    if expansion.pullBegan?(top + dy) == true { drag.origin = top }
                }
            }
            .onEnded { value in
                pullEnded(velocity: drag.velocity.velocity(
                    liftedAt: value.location.y, time: value.time.timeIntervalSinceReferenceDate))
            }
    }

    /// The touch is over: lifted (`onEnded`, first), or taken back by the system.
    private func pullEnded(velocity: CGFloat) {
        let pulled = drag.origin != nil
        drag = PullDrag()
        if pulled { expansion?.pullLetGo?(velocity) }
        guard hasPulled else { return }
        // The button's own answer to the lift comes first.
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            hasPulled = false
        }
    }
}

/// One touch's drag on the mini player.
private struct PullDrag {
    /// The way it left has been read: a drag that did not leave up pulls nothing later.
    var isDecided = false
    /// The accessory's top, the panel's place while the finger is where it touched down; nil
    /// while nothing is pulled.
    var origin: CGFloat?
    var velocity = PullVelocity()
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
    /// A swipe up began on the mini player: the root pulls the panel out, its top at the given
    /// place. False where it cannot be pulled (the root then shows the player its other way).
    @ObservationIgnored var pullBegan: ((_ top: CGFloat) -> Bool)?
    /// The finger let the pull go, moving this many points a second (positive down).
    @ObservationIgnored var pullLetGo: ((_ velocity: CGFloat) -> Void)?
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
