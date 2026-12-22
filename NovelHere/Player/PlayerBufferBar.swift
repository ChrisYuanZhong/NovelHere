import ListeningShared
import SwiftUI

/// The cloud audio ahead of the playhead (PLAN 6.3, `NowPlayingParts.buffer`), in
/// listening time at the current speed. The bar spans the "向前缓冲" setting: stored audio
/// solid, audio still arriving lighter, and a mark at the target the scheduler fills to
/// now (it grows with the time stayed after a seek). What was played of the chapter is the
/// chapter progress, shown apart: the buffer counts across chapter ends.
struct PlayerBufferBar: View {
    @Environment(AppModel.self) private var model

    /// Only cloud audio is buffered: the bar is shown while a cloud voice can be used (a
    /// config switched on, and the user's agreement); otherwise it would read zero for good.
    static func isShown(in model: AppModel) -> Bool {
        model.canUseCloudVoice
    }

    var body: some View {
        let level = model.playing.buffer
        let scale = max(level.settingAheadSeconds, level.targetAheadSeconds, level.plannedAheadSeconds, 1)
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { proxy in
                let width = proxy.size.width
                ZStack(alignment: .leading) {
                    PlayerBlendedFill(shape: Capsule(), style: .fill.tertiary)
                    Capsule().fill(.tint.opacity(0.35))
                        .frame(width: width * fraction(level.plannedAheadSeconds, of: scale))
                    Capsule().fill(.tint)
                        .frame(width: width * fraction(level.storedAheadSeconds, of: scale))
                    if level.targetAheadSeconds > 0 {
                        Rectangle().fill(.primary)
                            .frame(width: 2)
                            .offset(x: min(width * fraction(level.targetAheadSeconds, of: scale), width - 2))
                    }
                }
            }
            .frame(height: 8)

            HStack {
                Text("\(PlayerFormat.duration(level.storedAheadSeconds)) buffered")
                Spacer()
                Text("Target \(PlayerFormat.duration(level.targetAheadSeconds))")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Buffer"))
        .accessibilityValue(
            Text(
                "\(PlayerFormat.spokenDuration(level.storedAheadSeconds)) buffered, \(PlayerFormat.spokenDuration(Self.arrivingSeconds(level))) arriving, target \(PlayerFormat.spokenDuration(level.targetAheadSeconds))"
            ))
    }

    private static func arrivingSeconds(_ level: BufferLevel) -> TimeInterval {
        max(level.plannedAheadSeconds - level.storedAheadSeconds, 0)
    }

    private func fraction(_ seconds: TimeInterval, of scale: TimeInterval) -> CGFloat {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return CGFloat(min(seconds / scale, 1))
    }
}
