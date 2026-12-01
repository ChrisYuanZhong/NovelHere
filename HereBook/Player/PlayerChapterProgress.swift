import ListeningCoordinator
import SwiftUI

/// Elapsed and total time in the playing chapter, in book time at 1x as the lock screen
/// shows it (`NowPlayingParts.timing`, PLAN 6.9 "Book time").
///
/// The coordinator publishes the elapsed time at sentence boundaries, seconds apart, so
/// while audio plays the figure moves on by itself from the last one received, at the speed
/// of the audio heard (as the lock screen's does), and the next boundary sets it right again.
struct PlayerChapterProgress: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let timing = model.playing.timing
        TimelineView(.animation(minimumInterval: 0.5, paused: !timing.isAdvancing)) { context in
            let elapsed = timing.elapsed(at: context.date)
            VStack(spacing: 4) {
                if let duration = timing.duration, duration > 0 {
                    ProgressView(value: min(elapsed, duration), total: duration)
                }
                HStack {
                    Text(verbatim: PlayerFormat.duration(elapsed))
                    Spacer()
                    if let duration = timing.duration {
                        Text(verbatim: PlayerFormat.duration(duration))
                    }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Chapter Progress"))
            .accessibilityValue(Self.accessibilityValue(elapsed: elapsed, duration: timing.duration))
        }
    }

    private static func accessibilityValue(elapsed: TimeInterval, duration: TimeInterval?) -> Text {
        let elapsedText = PlayerFormat.duration(elapsed)
        guard let duration else { return Text(verbatim: elapsedText) }
        return Text("\(elapsedText) of \(PlayerFormat.duration(duration))")
    }
}
