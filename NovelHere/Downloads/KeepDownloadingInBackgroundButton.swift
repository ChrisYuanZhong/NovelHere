import Listening
import SwiftUI

/// Keep Downloading in Background (decision 115), under "Keeps going while NovelHere is
/// open." in the Downloads list's footer and 听书's Downloads section. iOS gives a download
/// background time only in answer to a tap, so one that continued by itself (on open, or
/// after its task ended) offers this button; a tap asks as Resume does. It shows only while
/// one of `records` runs with no background task, none is being asked for and the last
/// request was not refused (`DownloadRecord.offersBackgroundTime`); otherwise it is nothing
/// and the line stands alone.
struct KeepDownloadingInBackgroundButton: View {
    let records: [DownloadRecord]
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.downloads.offersBackgroundTime(records) {
            Button {
                model.downloads.keepDownloadingInBackground()
            } label: {
                Text("Keep Downloading in Background", comment: "Button under \"Keeps going while NovelHere is open.\": asks iOS for background time so the running download goes on after you leave NovelHere (decision 115).")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .textCase(nil)
        }
    }
}
