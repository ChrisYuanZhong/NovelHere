import Listening
import ListeningCoordinator
import SwiftUI

/// Stop Listening (requests-10b/10c, decision 68), after Play wherever the app has one: stops
/// the open book and clears its listening position (`AppModel.stopOpenBook`), with no
/// confirmation. Shown only while `model.playing.hasListeningPosition`; with
/// `keepsRoomWhenHidden` (the full player) it keeps its room while hidden, so Play never moves.
struct PlayerStopButton: View {
    @Environment(AppModel.self) private var model
    let place: ListeningStopPlace
    var font: Font = .title3
    /// Keeps its room while hidden: the full player's row never moves.
    var keepsRoomWhenHidden = false
    /// After the Stop has run (the full player moves VoiceOver's focus to Play).
    var onStopped: (() -> Void)?

    var body: some View {
        // Also for the book that ended, which has no listening position left (the end counts
        // as a Stop, decision 91): its Stop puts the finished players away.
        let shows = model.playing.hasListeningPosition || model.playing.state == .ended
        if shows || keepsRoomWhenHidden {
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
            .opacity(shows ? 1 : 0)
            .allowsHitTesting(shows)
            .accessibilityHidden(!shows)
            .animation(.easeInOut(duration: 0.2), value: shows)
        }
    }
}
