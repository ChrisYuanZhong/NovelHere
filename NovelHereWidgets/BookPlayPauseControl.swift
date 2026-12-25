import AppIntents
import SwiftUI
import WidgetKit

private struct BookPlaybackProvider: ControlValueProvider {
    var previewValue: Bool { false }

    func currentValue() async throws -> Bool {
        BookControlState.shared.isPlaying
    }
}

struct BookPlayPauseControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: BookControlState.kind, provider: BookPlaybackProvider()) { playing in
            ControlWidgetToggle("Play or Pause Book", isOn: playing, action: SetBookPlaybackIntent()) { isOn in
                if isOn {
                    Label("Playing", systemImage: "book.fill")
                } else {
                    Label("Paused", systemImage: "book.closed.fill")
                }
            }
        }
        .displayName("Play or Pause Book")
        .description("Pauses the book, or plays it on from where you stopped.")
    }
}
