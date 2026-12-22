import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// The book's Live Activity: its title, the chapter and one Play/Pause button. A tap
/// anywhere else opens NovelHere.
struct ListeningActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ListeningActivityAttributes.self) { context in
            HStack(spacing: 12) {
                BookSymbol()
                    .font(.title2)
                BookTitles(state: context.state)
                PlayPauseButton(isPlaying: context.state.isPlaying)
            }
            .padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    BookSymbol()
                        .font(.title2)
                        .frame(maxHeight: .infinity)
                }
                DynamicIslandExpandedRegion(.center) {
                    BookTitles(state: context.state)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    PlayPauseButton(isPlaying: context.state.isPlaying)
                        .frame(maxHeight: .infinity)
                }
            } compactLeading: {
                BookSymbol()
            } compactTrailing: {
                PlayStateSymbol(isPlaying: context.state.isPlaying)
            } minimal: {
                BookSymbol()
            }
        }
    }
}

private struct BookSymbol: View {
    var body: some View {
        Image(systemName: "book.fill")
            .foregroundStyle(.tint)
            .accessibilityHidden(true)
    }
}

/// Playing or paused, where there is no room for a button.
private struct PlayStateSymbol: View {
    let isPlaying: Bool

    var body: some View {
        Image(systemName: isPlaying ? "waveform" : "pause.fill")
            .contentTransition(.symbolEffect(.replace))
            .accessibilityLabel(isPlaying ? Text("Playing") : Text("Paused"))
    }
}

/// The book's own words: never localized.
private struct BookTitles: View {
    let state: ListeningActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: state.title)
                .font(.headline)
            if let chapter = state.chapter {
                Text(verbatim: chapter)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct PlayPauseButton: View {
    let isPlaying: Bool

    var body: some View {
        Button(intent: BookPlayPauseIntent()) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.title2)
                .contentTransition(.symbolEffect(.replace))
                // The symbols differ in width: the button keeps its size.
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isPlaying ? Text("Pause") : Text("Play"))
    }
}
