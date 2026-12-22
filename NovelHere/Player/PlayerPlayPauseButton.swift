import Listening
import ListeningCoordinator
import SwiftUI

/// Which command a play button offers. Pure.
enum PlayPauseOffer {
    /// Pause while audio is heard or on its way, and while a play waits for its chapter
    /// (`NowPlayingSnapshot.isPlayWaiting`). That wait has no time limit (decision 121) and
    /// the play state does not change until the chapter comes; with Play still offered, a
    /// tap only joined the wait, and nothing in the app but Stop, which takes the book's
    /// listening position with it, ended the wait and the read behind it (release review).
    /// Pause ends them and leaves the book paused where it was. The same for a play whose
    /// audio has not started yet (`NowPlayingSnapshot.isPlayStarting`), so that the button
    /// answers the tap.
    static func isPause(state: PlayState, isPlayWaiting: Bool) -> Bool {
        AppModel.isAudible(state) || isPlayWaiting
    }
}

/// Play or pause the open book. It shows pause while audio is heard or on its way (loading,
/// waiting for the network) or a play starts or waits for its chapter (`PlayPauseOffer`), so the
/// button always offers the command that would change what the listener hears, or will.
struct PlayerPlayPauseButton: View {
    @Environment(AppModel.self) private var model
    /// The symbol's font: the mini player's is small, the full player's large.
    var font: Font = .title3

    var body: some View {
        let isAudible = model.playing.offersPause
        Button {
            Task { await model.togglePlayPause() }
        } label: {
            Image(systemName: isAudible ? "pause.fill" : "play.fill")
                .font(font)
                .contentTransition(.symbolEffect(.replace))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isAudible ? Text("Pause") : Text("Play"))
    }
}
