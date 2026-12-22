import AppIntents
import SwiftUI
import WidgetKit

/// Play or pause the book from Control Center, the Lock Screen's corners or the Action
/// button. It keeps no state: the app and the extension share none, and a control that
/// showed the wrong one would be worse than a symbol for both.
struct BookPlayPauseControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.chriszhong.NovelHere.Widgets.playPause") {
            ControlWidgetButton(action: BookPlayPauseIntent()) {
                Label("Play or Pause Book", systemImage: "playpause.fill")
            }
        }
        .displayName("Play or Pause Book")
        .description("Pauses the book, or plays it on from where you stopped.")
    }
}
