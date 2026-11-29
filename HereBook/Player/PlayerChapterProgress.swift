import ListeningCoordinator
import SwiftUI

/// Elapsed and total time in the playing chapter, in audio time at 1x as the lock screen
/// shows it (`NowPlayingSnapshot.chapterElapsedSeconds`, `.chapterDurationSeconds`).
///
/// The coordinator publishes the elapsed time at sentence boundaries, seconds apart, so
/// while audio plays the figure moves on by itself from the last one received at the
/// current speed, and the next boundary sets it right again.
struct PlayerChapterProgress: View {
    let snapshot: NowPlayingSnapshot

    /// When the elapsed time or the play state last changed: the time moves on from there.
    @State private var received = Date.now

    var body: some View {
        let isAdvancing = snapshot.state == .playing || snapshot.state == .onDeviceVoice
        TimelineView(.animation(minimumInterval: 0.5, paused: !isAdvancing)) { context in
            let elapsed = elapsed(at: context.date, isAdvancing: isAdvancing)
            VStack(spacing: 4) {
                if let duration = snapshot.chapterDurationSeconds, duration > 0 {
                    ProgressView(value: min(elapsed, duration), total: duration)
                }
                HStack {
                    Text(verbatim: PlayerFormat.duration(elapsed))
                    Spacer()
                    if let duration = snapshot.chapterDurationSeconds {
                        Text(verbatim: PlayerFormat.duration(duration))
                    }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Chapter Progress"))
            .accessibilityValue(accessibilityValue(elapsed: elapsed))
        }
        .onChange(of: snapshot.chapterElapsedSeconds) {
            received = .now
        }
        .onChange(of: snapshot.state) {
            received = .now
        }
    }

    private func elapsed(at date: Date, isAdvancing: Bool) -> TimeInterval {
        var elapsed = snapshot.chapterElapsedSeconds
        if isAdvancing { elapsed += max(date.timeIntervalSince(received), 0) * snapshot.rate }
        if let duration = snapshot.chapterDurationSeconds { elapsed = min(elapsed, duration) }
        return elapsed
    }

    private func accessibilityValue(elapsed: TimeInterval) -> Text {
        let elapsedText = PlayerFormat.duration(elapsed)
        guard let duration = snapshot.chapterDurationSeconds else { return Text(verbatim: elapsedText) }
        return Text("\(elapsedText) of \(PlayerFormat.duration(duration))")
    }
}
