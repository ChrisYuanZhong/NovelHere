import ListeningCoordinator
import SwiftUI

/// Elapsed and total time in the playing chapter, in book time at 1x as the lock screen
/// shows it (`NowPlayingParts.timing`, PLAN 6.9 "Book time").
///
/// The coordinator publishes the elapsed time at sentence boundaries, seconds apart, so
/// while audio plays the figure moves on by itself from the last one received, at the speed
/// of the audio heard (as the lock screen's does), and the next boundary sets it right again.
///
/// The compact player (requests-10 decision 65) has no title block, so it gives the play
/// state's word (Loading, Waiting for network, On-device voice, Finished) to show centered
/// between the two times; VoiceOver reads it before the times ("Loading · 24:02 of 24:16").
struct PlayerChapterProgress: View {
    @Environment(AppModel.self) private var model
    /// `PlayerStateText.word(for:)`, or nil where the title block says it.
    var stateWord: String?

    var body: some View {
        let timing = model.playing.timing
        TimelineView(.animation(minimumInterval: 0.5, paused: !timing.isAdvancing)) { context in
            let elapsed = timing.elapsed(at: context.date)
            VStack(spacing: 4) {
                if let duration = timing.duration, duration > 0 {
                    ProgressView(value: min(elapsed, duration), total: duration)
                }
                HStack(spacing: 8) {
                    Text(verbatim: PlayerFormat.duration(elapsed))
                    Spacer(minLength: 0)
                    if let stateWord {
                        Text(verbatim: stateWord)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Spacer(minLength: 0)
                    }
                    if let duration = timing.duration {
                        Text(verbatim: PlayerFormat.duration(duration))
                    }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Chapter Progress"))
            .accessibilityValue(
                Text(verbatim: Self.accessibilityValueText(word: stateWord, elapsed: elapsed, duration: timing.duration)))
        }
    }

    /// "24:02 of 24:16", the elapsed time alone while the chapter's length is unknown, and the
    /// state's word first when there is one ("Loading · 24:02 of 24:16").
    static func accessibilityValueText(word: String?, elapsed: TimeInterval, duration: TimeInterval?) -> String {
        let elapsedText = PlayerFormat.duration(elapsed)
        let times = duration.map { String(localized: "\(elapsedText) of \(PlayerFormat.duration($0))") } ?? elapsedText
        guard let word, !word.isEmpty else { return times }
        return [word, times].joined(separator: " · ")
    }
}
