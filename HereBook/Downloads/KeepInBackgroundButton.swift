import SwiftUI

/// Keep Downloading in Background (design-3 §5.1, §8.2): iOS allows background time for a
/// download only in answer to a person's tap, so a download continued by itself (after a
/// relaunch, or after the task ended) offers this button. Full width and bordered, with its
/// line under it. It shows itself only while HereBook is open, a download runs with no
/// background task, and background time isn't known to be unavailable; otherwise it is
/// nothing, so a List shows no row for it.
struct KeepInBackgroundButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.downloads.offersKeepDownloadingInBackground {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    model.downloads.keepDownloadingInBackground()
                } label: {
                    Text("Keep Downloading in Background", comment: "Button: ask iOS for background time so the running download goes on after you leave HereBook (design-3 §5.1, §8.2).")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Text("Tap before you leave HereBook so the download keeps going.", comment: "The line under Keep Downloading in Background (design-3 §8.2).")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
