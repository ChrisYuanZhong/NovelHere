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
        if record.state == .paused {
            Button {
                model.downloads.resume(record.id)
            } label: {
                Label {
                    Text("Resume Download", comment: "Resume a paused download; it goes to the back of the queue (design-3 §2, §8.3).")
                } icon: {
                    Image(systemName: "arrow.clockwise.circle")
                }
            }
        } else {
            Button {
                model.downloads.pause(record.id)
            } label: {
                Label {
                    Text("Pause Download", comment: "Pause a running or waiting download (design-3 §2, §8.3).")
                } icon: {
                    Image(systemName: "pause.circle")
                }
            }
        }
    }
}
