import Listening
import SwiftUI
import TTSPlanning

/// Pause Download, or Resume Download for a paused one (design-3 §2, §8.3): a label with
/// its icon, in the library's long-press menu, the Downloads list's swipe and menu, 听书's
/// row (icon only) and a download's details (title only); the caller picks the label style.
struct DownloadPauseResumeButton: View {
    let record: DownloadRecord
    @Environment(AppModel.self) private var model

    var body: some View {
        // One button in both states: it keeps VoiceOver's focus, and its symbol changes in place.
        let isPaused = record.state == .paused
        Button {
            if isPaused { model.downloads.resume(record.id) } else { model.downloads.pause(record.id) }
        } label: {
            Label {
                isPaused
                    ? Text("Resume Download", comment: "Resume a paused download; it goes to the back of the queue (design-3 §2, §8.3).")
                    : Text("Pause Download", comment: "Pause a running or waiting download (design-3 §2, §8.3).")
            } icon: {
                Image(systemName: isPaused ? "arrow.clockwise.circle" : "pause.circle")
                    .contentTransition(.symbolEffect(.replace))
            }
        }
    }
}
