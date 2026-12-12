import SwiftUI

/// The library row's download glyph (design-3 §8.1): a 16 pt ring (scaled with the text) that fills with an
/// unfinished download (a pause glyph inside while paused, lighter while it waits), and
/// `arrow.down.circle.fill` once one finished. Display only: the row is the button, and its
/// combined accessibility element reads `DownloadText.ring`.
struct DownloadRing: View {
    let summary: DownloadShelfSummary
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 16 points at the default text size, growing with it, so the state stays readable
    /// beside text three times as large.
    @ScaledMetric(relativeTo: .subheadline) private var size: CGFloat = 16

    static let lineWidth: CGFloat = 2

    var body: some View {
        Group {
            switch summary.kind {
            case .finished:
                Image(systemName: "arrow.down.circle.fill")
                    .resizable()
                    .foregroundStyle(.secondary)
            case .downloading, .waiting, .paused:
                ZStack {
                    Circle()
                        .stroke(.fill.tertiary, lineWidth: Self.lineWidth)
                    Circle()
                        .trim(from: 0, to: max(min(summary.fraction, 1), 0.02))
                        .stroke(.tint, style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .opacity(summary.kind == .waiting ? 0.45 : 1)
                    if summary.kind == .paused {
                        Image(systemName: "pause.fill")
                            .font(.system(size: size * 0.375, weight: .bold))
                            .foregroundStyle(.tint)
                    }
                }
                .padding(Self.lineWidth / 2)
                .animation(reduceMotion ? nil : .default, value: summary.fraction)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel(Text(DownloadText.ring(summary)))
    }
}
