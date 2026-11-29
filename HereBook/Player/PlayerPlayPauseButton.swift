import Listening
import ListeningCoordinator
import SwiftUI

/// Play or pause the open book. It shows pause while audio is heard or on its way (loading,
/// waiting for the network), so the button always offers the command that would change
/// what the listener hears.
struct PlayerPlayPauseButton: View {
    @Environment(AppModel.self) private var model
    /// The symbol's font: the mini player's is small, the full player's large.
    var font: Font = .title3

    var body: some View {
        let isAudible = AppModel.isAudible(model.nowPlaying.state)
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
