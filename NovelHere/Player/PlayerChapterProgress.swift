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
/// before the times, which it hears in words ("Loading · 24 minutes, 2 seconds of 24 minutes,
/// 16 seconds").
///
/// It stands still while it is not drawn (`isPlayerDrawn`), and reads the clock itself as it is
/// drawn again: the timeline's date is then still the one it stopped at.
struct PlayerChapterProgress: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isPlayerDrawn) private var isDrawn
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// `PlayerStateText.word(for:)`, or nil where something else says it (听书's card).
    var stateWord: String?
    /// The word fades out as the full player goes large when the large title block says the
    /// state instead (Show Sentence as Lyrics off, decision 76).
    var stateWordOpacity: Double = 1
    /// Meanwhile its line of its own (the larger text sizes) closes, so the times and what is
    /// under them rise with the fade rather than jump when the word goes (0 to 1, a share of
    /// its height; `PlayerCollapse.barRoom`).
    var stateWordRoom: CGFloat = 1

    var body: some View {
        let timing = model.playing.timing
        TimelineView(.animation(minimumInterval: 0.5, paused: !timing.isAdvancing || !isDrawn)) { context in
            let elapsed = timing.elapsed(at: max(context.date, .now))
            VStack(spacing: 4) {
                if let duration = timing.duration, duration > 0 {
                    ProgressView(value: min(elapsed, duration), total: duration)
                }
                // One layout for both heights, so the times keep their identity and slide
                // with the column as the player changes height; the word comes and goes.
                TimeRowLayout(wordRoom: stateWordRoom) {
                    Text(verbatim: PlayerFormat.duration(elapsed))
                        .layoutValue(key: TimeRowLayout.Role.self, value: .elapsed)
                    if let stateWord {
                        // On its own line, shown down to the height of its room.
                        TopReveal {
                            Text(verbatim: stateWord)
                                .multilineTextAlignment(.center)
                        }
                        .clipped()
                        .opacity(stateWordOpacity)
                        .layoutValue(key: TimeRowLayout.Role.self, value: .word)
                        .transition(.playerFade)
                    }
                    if let duration = timing.duration {
                        Text(verbatim: PlayerFormat.duration(duration))
                            .layoutValue(key: TimeRowLayout.Role.self, value: .total)
                    }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .animation(reduceMotion ? nil : .default, value: stateWord)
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

    /// "24 minutes, 2 seconds of 24 minutes, 16 seconds", the elapsed time alone while the
    /// chapter's length is unknown, and the state's word first when there is one.
    static func accessibilityValueText(word: String?, elapsed: TimeInterval, duration: TimeInterval?) -> String {
        let elapsedText = PlayerFormat.spokenDuration(elapsed)
        let times = duration.map { duration in
            // A key of its own: the shown "%@ of %@" is a slash in Chinese.
            String(
                localized: "Spoken Time: %@ of %@",
                defaultValue: "\(elapsedText) of \(PlayerFormat.spokenDuration(duration))",
                comment: "VoiceOver: the time in the playing chapter and the chapter's length, both in words, such as “24 minutes, 2 seconds of 24 minutes, 16 seconds”.")
        } ?? elapsedText
        guard let word, !word.isEmpty else { return times }
        return [word, times].joined(separator: " · ")
    }
}

extension EnvironmentValues {
    /// Whether the player here is on screen: false in the pull's panel while no pull shows
    /// (`PlayerPullPanel`), whose player is laid out ahead of time and would otherwise tick,
    /// unseen, for as long as audio plays.
    @Entry var isPlayerDrawn = true
}

/// The time row (requests-10): the elapsed time at the leading edge, the chapter's length at
/// the trailing one, and the play state's word centered between them while it fits there
/// whole on one line; else (the largest text sizes, a longer word) the word goes on lines of
/// its own above the times, centered, so it is never cut short. A layout rather than
/// `ViewThatFits`, so the texts keep their identity when the word comes or goes.
///
/// `wordRoom` (0 to 1) is how much of the word's own lines, and the spacing under them, the
/// row keeps (decision 76: closing as the word fades while the full player goes large); the
/// word is offered that height, the rest of it hidden (`TopReveal`). Beside the times it
/// takes no room of its own, and the room is not used.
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
    /// The share of the word's own lines the row keeps.
    var wordRoom: CGFloat = 1

    init(spacing: CGFloat = 8, lineSpacing: CGFloat = 2, wordRoom: CGFloat = 1) {
        self.spacing = spacing
        self.lineSpacing = lineSpacing
        self.wordRoom = wordRoom
    }

    /// The word's own lines' room over the times: their height and the spacing under them, in
    /// proportion to `room`.
    static func wordLinesRoom(word: CGFloat, lineSpacing: CGFloat, room: CGFloat) -> CGFloat {
        (word + lineSpacing) * min(max(room, 0), 1)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let parts = Parts(subviews)
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? parts.inlineWidth(spacing: spacing)
        let row = parts.timesHeight
        guard let word = parts.word, !parts.fitsInline(in: width, spacing: spacing) else {
            return CGSize(width: width, height: max(row, parts.word.map { $0.sizeThatFits(.unspecified).height } ?? 0))
        }
        let stacked = word.sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(
            width: width,
            height: Self.wordLinesRoom(word: stacked.height, lineSpacing: lineSpacing, room: wordRoom) + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let parts = Parts(subviews)
        var row = bounds
        if let word = parts.word, !parts.fitsInline(in: bounds.width, spacing: spacing) {
            let size = word.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            let room = Self.wordLinesRoom(word: size.height, lineSpacing: lineSpacing, room: wordRoom)
            word.place(
                at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top,
                proposal: ProposedViewSize(width: bounds.width, height: max(room - lineSpacing, 0)))
            row = CGRect(x: bounds.minX, y: bounds.minY + room, width: bounds.width, height: parts.timesHeight)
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

/// Its content laid out whole from its top, at the width offered and its own height, and as
/// tall as the height offered, at most the content's: clipped, it shows the content's top
/// down to that height (the time row's word as its line closes).
struct TopReveal: Layout {
    /// Its height for an offered one (nil: none offered) and the content's own.
    static func height(offered: CGFloat?, content: CGFloat) -> CGFloat {
        guard let offered, offered.isFinite else { return content }
        return min(max(offered, 0), content)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let size = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: Self.height(offered: proposal.height, content: size.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let content = subviews.first else { return }
        content.place(
            at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top,
            proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}
