import ListeningCoordinator
import SwiftUI

/// Elapsed and total time in the playing chapter, in book time at 1x as the lock screen
/// shows it (`NowPlayingParts.timing`, PLAN 6.9 "Book time").
///
/// The coordinator publishes the elapsed time at sentence boundaries, seconds apart, so
/// while audio plays the figure moves on by itself from the last one received, at the speed
/// of the audio heard (as the lock screen's does), and the next boundary sets it right again.
///
/// The full player (requests-10 decision 65; at both heights since decision 75 gave the
/// title block's chapter line to the chapter alone) gives the play state's word (Loading,
/// Waiting for network, On-device voice, Finished) to show centered between the two times,
/// or on a line of its own above them when it does not fit there whole; VoiceOver reads it
/// before the times ("Loading · 24:02 of 24:16").
struct PlayerChapterProgress: View {
    @Environment(AppModel.self) private var model
    /// `PlayerStateText.word(for:)`, or nil where something else says it (听书's card).
    var stateWord: String?

    var body: some View {
        let timing = model.playing.timing
        TimelineView(.animation(minimumInterval: 0.5, paused: !timing.isAdvancing)) { context in
            let elapsed = timing.elapsed(at: context.date)
            VStack(spacing: 4) {
                if let duration = timing.duration, duration > 0 {
                    ProgressView(value: min(elapsed, duration), total: duration)
                }
                // One layout for both heights, so the times keep their identity and slide
                // with the column as the player changes height; the word comes and goes.
                TimeRowLayout {
                    Text(verbatim: PlayerFormat.duration(elapsed))
                        .layoutValue(key: TimeRowLayout.Role.self, value: .elapsed)
                    if let stateWord {
                        Text(verbatim: stateWord)
                            .multilineTextAlignment(.center)
                            .layoutValue(key: TimeRowLayout.Role.self, value: .word)
                    }
                    if let duration = timing.duration {
                        Text(verbatim: PlayerFormat.duration(duration))
                            .layoutValue(key: TimeRowLayout.Role.self, value: .total)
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
        // Moved as one piece while the player changes height: a tick of the time (or the
        // state word coming) mid-move then lands where the piece is, not where it is going.
        .geometryGroup()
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

/// The time row (requests-10): the elapsed time at the leading edge, the chapter's length at
/// the trailing one, and the play state's word centered between them while it fits there
/// whole on one line; else (the largest text sizes, a longer word) the word goes on lines of
/// its own above the times, centered, so it is never cut short. A layout rather than
/// `ViewThatFits`, so the texts keep their identity when the word comes or goes.
struct TimeRowLayout: Layout {
    /// Which text a subview is.
    enum Role: LayoutValueKey {
        case elapsed, word, total
        static let defaultValue = Role.elapsed
    }

    /// Between the word and either time.
    var spacing: CGFloat = 8
    /// Between the word's own lines and the times under them.
    var lineSpacing: CGFloat = 2

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let parts = Parts(subviews)
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? parts.inlineWidth(spacing: spacing)
        let row = parts.timesHeight
        guard let word = parts.word, !parts.fitsInline(in: width, spacing: spacing) else {
            return CGSize(width: width, height: max(row, parts.word.map { $0.sizeThatFits(.unspecified).height } ?? 0))
        }
        let stacked = word.sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: width, height: stacked.height + lineSpacing + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let parts = Parts(subviews)
        var row = bounds
        if let word = parts.word, !parts.fitsInline(in: bounds.width, spacing: spacing) {
            let size = word.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            word.place(
                at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top,
                proposal: ProposedViewSize(width: bounds.width, height: size.height))
            row = CGRect(
                x: bounds.minX, y: bounds.minY + size.height + lineSpacing, width: bounds.width,
                height: parts.timesHeight)
        } else if let word = parts.word {
            // Centered in the gap between the two times.
            let leading = bounds.minX + (parts.elapsed?.sizeThatFits(.unspecified).width ?? 0)
            let trailing = bounds.maxX - (parts.total?.sizeThatFits(.unspecified).width ?? 0)
            word.place(at: CGPoint(x: (leading + trailing) / 2, y: bounds.midY), anchor: .center, proposal: .unspecified)
        }
        parts.elapsed?.place(at: CGPoint(x: row.minX, y: row.midY), anchor: .leading, proposal: .unspecified)
        parts.total?.place(at: CGPoint(x: row.maxX, y: row.midY), anchor: .trailing, proposal: .unspecified)
    }

    /// The subviews by role.
    private struct Parts {
        var elapsed: LayoutSubview?
        var word: LayoutSubview?
        var total: LayoutSubview?

        init(_ subviews: Subviews) {
            for subview in subviews {
                switch subview[Role.self] {
                case .elapsed: elapsed = subview
                case .word: word = subview
                case .total: total = subview
                }
            }
        }

        /// The two times' height (the word's when alone on their line).
        var timesHeight: CGFloat {
            max(elapsed?.sizeThatFits(.unspecified).height ?? 0, total?.sizeThatFits(.unspecified).height ?? 0)
        }

        /// The times and the word on one line, each whole.
        func inlineWidth(spacing: CGFloat) -> CGFloat {
            let widths = [elapsed, word, total].compactMap { $0?.sizeThatFits(.unspecified).width }
            return widths.reduce(0, +) + spacing * CGFloat(max(widths.count - 1, 0))
        }

        func fitsInline(in width: CGFloat, spacing: CGFloat) -> Bool {
            inlineWidth(spacing: spacing) <= width
        }
    }
}
