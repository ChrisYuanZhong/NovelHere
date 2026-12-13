import Listening
import ListeningCoordinator
import SwiftUI

/// Stop Listening (requests-10b/10c, decision 68), after Play wherever the app has one: stops
/// the open book and clears its listening position (`AppModel.stopOpenBook`), with no
/// confirmation. Shown only while there is something to stop (`shows`), fading in or out as
/// it comes and goes; the full player animates its row's layout with it, so Play slides to
/// the row's center when Stop goes (the owner's request, decision 95).
struct PlayerStopButton: View {
    @Environment(AppModel.self) private var model
    let place: ListeningStopPlace
    var font: Font = .title3
    /// After the Stop has run (the full player moves VoiceOver's focus to Play).
    var onStopped: (() -> Void)?

    /// Whether Stop shows for `playing`: while it has a listening position, and also for the
    /// book that ended, which has none left (the end counts as a Stop, decision 91): its Stop
    /// puts the finished players away. Also while a command waits for a chapter of the book
    /// (`NowPlayingParts.openBookWait`, decision 121), whatever position it has: the play of
    /// a stopped book has none yet, and Stop ends the wait and the read behind it, as the
    /// play button's Pause does (`PlayPauseOffer`), and puts the players away.
    static func shows(for playing: NowPlayingParts) -> Bool {
        playing.hasListeningPosition || playing.state == .ended || playing.openBookWait != nil
    }

    var body: some View {
        if Self.shows(for: model.playing) {
            Button {
                Task {
                    await model.stopOpenBook(from: place)
                    onStopped?()
                }
            } label: {
                Image(systemName: "stop.fill")
                    .font(font)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Stop Listening"))
            .accessibilityHint(Text("Clears this book's listening position."))
            .transition(.opacity)
        }
    }
}
