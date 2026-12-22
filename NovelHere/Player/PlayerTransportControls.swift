import Listening
import ListeningCoordinator
import SwiftUI
import TTSPlanning

/// The full player's moves: go back, play/pause and Stop, go forward (requests-10 decision
/// 66: the sentence buttons gone; decision 68: Stop after Play, the two a pair 20 points
/// apart, the step buttons 40 points from the pair), and at the large height previous / next
/// chapter under them (the compact player has none, decision 65). Stop shows only while the
/// open book has a listening position; as it comes or goes the row slides to its new layout,
/// so with Stop gone Play sits in the row's center (the owner's request, decision 95: its
/// empty room looked wrong; under Reduce Motion it changes at once); after a Stop, VoiceOver's focus goes to Play. Every move goes to the
/// coordinator, which lands it on a sentence start (PLAN 6.11: seconds are listening time at
/// the current speed) and keeps playing if it was; a move that fails shows as the snapshot's
/// `lastError`.
///
/// Go back and go forward move by the buttons' Go Back / Go Forward step (Skip Steps →
/// Buttons, 30 s by default; the same step Previous / Next does on the lock screen,
/// requests-9). Button Style draws them as arrows (◀◀ ▶▶, the default) or as circular arrows
/// with the step's number when SF Symbols draws it; VoiceOver reads the step in both. A touch
/// and hold opens a menu with Jump Back / Jump Forward, the buttons' Jump step; VoiceOver has
/// it as an action of the button.
struct PlayerTransportControls: View {
    @Environment(AppModel.self) private var model
    /// The large layout's share of the player (`PlayerCollapse.progress`): Previous / Next
    /// Chapter show under the row at 1 (large) and are gone at 0 (compact); between, as the
    /// sheet goes from one height to the other, their room opens under the row and they grow
    /// into it, fading in near large, or fade out and shrink as it closes (`PlayerCollapse`).
    var progress: CGFloat = 1

    /// Between each step button and the play/pause–Stop pair: they sit together in the
    /// middle, not spread to the edges.
    static let spacing: CGFloat = 40
    /// Between play/pause and Stop, which read as one control (decision 68).
    static let pairSpacing: CGFloat = 20

    /// VoiceOver's focus goes to Play after a Stop.
    @AccessibilityFocusState private var isPlayFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let steps = model.settings.steps
        let style = model.settings.stepButtonStyle
        VStack(spacing: 0) {
            HStack(spacing: Self.spacing) {
                stepButton(.backward, go: steps.goStep(.buttons), jump: steps.jumpStep(.buttons), style: style)
                HStack(spacing: Self.pairSpacing) {
                    PlayerPlayPauseButton(font: .system(.largeTitle))
                        .accessibilityFocused($isPlayFocused)
                    PlayerStopButton(place: .fullPlayer, font: .title2) {
                        isPlayFocused = true
                    }
                }
                stepButton(.forward, go: steps.goStep(.buttons), jump: steps.jumpStep(.buttons), style: style)
            }
            .animation(reduceMotion ? nil : .smooth, value: PlayerStopButton.shows(for: model.playing))
            .font(.title2)
            .buttonStyle(.plain)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)

            // Always there, its room going with the player's height, so the rows below slide
            // with its bottom edge, and drawn at the room's share from its top, so it always
            // fits the room whole, never cut by its edge (as the cover above,
            // `FullPlayerView.collapsingHeader`).
            let room = PlayerCollapse.chapterRoom(progress)
            RevealedHeight(fraction: room) {
                chapterRow
                    .padding(.top, 20)
                    .scaleEffect(max(room, 0.001), anchor: .top)
            }
            .clipped()
            .opacity(PlayerCollapse.chapterOpacity(progress))
            .allowsHitTesting(progress >= 1)
            .accessibilityHidden(progress < 1)
        }
    }

    /// Side by side while both fit the width, else stacked (the largest text sizes); chosen
    /// by the width alone, never by a height offered.
    private var chapterRow: some View {
        let chapter = model.playing.chapterIndex ?? 0
        let chapterCount = model.playing.book?.chapterCount ?? 0
        return ViewThatFits(in: .horizontal) {
            HStack {
                chapterButtons(chapter: chapter, count: chapterCount, spacer: true)
            }
            VStack(alignment: .leading, spacing: 12) {
                chapterButtons(chapter: chapter, count: chapterCount, spacer: false)
            }
        }
        .font(.subheadline)
    }

    @ViewBuilder
    private func chapterButtons(chapter: Int, count: Int, spacer: Bool) -> some View {
        // The touch areas reach 44 points into the room around the row, laid out as tall as
        // its text: less than the 20 points over it and the 24 under it, and stacked, half
        // the 12 points between the two.
        let outer: CGFloat = spacer ? 14 : 18
        let inner: CGFloat = spacer ? 14 : 6
        Button {
            seek(amount: 1, unit: .chapter, direction: .backward)
        } label: {
            Label("Previous Chapter", systemImage: "backward.end")
                .touchRoom(top: outer, bottom: inner)
        }
        .disabled(chapter <= 0)
        if spacer { Spacer(minLength: 16) }
        Button {
            seek(amount: 1, unit: .chapter, direction: .forward)
        } label: {
            Label {
                Text("Next Chapter")
            } icon: {
                Image(systemName: "forward.end")
            }
            .labelStyle(TrailingIconLabelStyle())
            .touchRoom(top: inner, bottom: outer)
        }
        .disabled(chapter + 1 >= count)
    }

    /// Go back or go forward by the buttons' step; a touch and hold offers the Jump.
    private func stepButton(_ direction: SeekDirection, go: SkipStep, jump: SkipStep, style: StepButtonStyle) -> some View {
        let back = direction == .backward
        let goLabel = back
            ? String(localized: "Go Back \(go.distance)", comment: "Full player: VoiceOver label of the go-back button, with the step (“Go Back 30 seconds”).")
            : String(localized: "Go Forward \(go.distance)", comment: "Full player: VoiceOver label of the go-forward button, with the step (“Go Forward 30 seconds”).")
        let jumpLabel = back
            ? String(localized: "Jump Back \(jump.distance)", comment: "Full player: the go-back button's touch-and-hold menu item and VoiceOver action (“Jump Back 5 minutes”).")
            : String(localized: "Jump Forward \(jump.distance)", comment: "Full player: the go-forward button's touch-and-hold menu item and VoiceOver action (“Jump Forward 5 minutes”).")
        let goAction: NavigateAction = back ? .goBack : .goForward
        let jumpAction: NavigateAction = back ? .bigStepBack : .bigStepForward
        return Menu {
            Button(jumpLabel, systemImage: jump.symbol(direction)) { navigate(jumpAction) }
        } label: {
            Image(systemName: style.symbol(direction, step: go))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        } primaryAction: {
            navigate(goAction)
        }
        .menuIndicator(.hidden)
        .tint(.primary)
        .accessibilityLabel(Text(verbatim: goLabel))
        .accessibilityAction(named: Text(verbatim: jumpLabel)) { navigate(jumpAction) }
    }

    private func navigate(_ action: NavigateAction) {
        Task { try? await model.services.coordinator.navigate(action, from: .buttons) }
    }

    private func seek(amount: Int, unit: SeekUnit, direction: SeekDirection) {
        let request = SeekRequest(amount: amount, unit: unit, direction: direction)
        Task { try? await model.services.coordinator.seek(request) }
    }
}

private extension View {
    /// Takes touches this far over and under the view, with nothing moved.
    func touchRoom(top: CGFloat, bottom: CGFloat) -> some View {
        padding(.top, top)
            .padding(.bottom, bottom)
            .contentShape(.rect)
            .padding(.top, -top)
            .padding(.bottom, -bottom)
    }
}

/// "Next Chapter" reads toward its arrow, mirroring "Previous Chapter".
private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.title
            configuration.icon
        }
    }
}
