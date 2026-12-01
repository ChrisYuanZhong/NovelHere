import Listening
import ListeningCoordinator
import SwiftUI
import TTSPlanning

/// The full player's moves: previous / next sentence, 15 s back and forward, play/pause,
/// previous / next chapter. Every move is a `SeekRequest` to the coordinator, which lands it
/// on a sentence start (PLAN 6.11: seconds are listening time at the current speed) and
/// keeps playing if it was; a move that fails shows as the snapshot's `lastError`.
struct PlayerTransportControls: View {
    @Environment(AppModel.self) private var model

    /// The full player's own skip interval (PLAN 6.9: ±15 s; the lock screen shows previous /
    /// next track instead, decision 59); the symbols say 15.
    private static let skipSeconds = 15

    var body: some View {
        let chapter = model.playing.chapterIndex ?? 0
        let chapterCount = model.playing.book?.chapterCount ?? 0
        VStack(spacing: 20) {
            HStack {
                move("Previous Sentence", systemImage: "backward.fill", amount: 1, unit: .sentence, direction: .backward)
                Spacer(minLength: 0)
                move("Back \(Self.skipSeconds) Seconds", systemImage: "gobackward.15", amount: Self.skipSeconds, unit: .second, direction: .backward)
                Spacer(minLength: 0)
                PlayerPlayPauseButton(font: .system(.largeTitle))
                Spacer(minLength: 0)
                move("Forward \(Self.skipSeconds) Seconds", systemImage: "goforward.15", amount: Self.skipSeconds, unit: .second, direction: .forward)
                Spacer(minLength: 0)
                move("Next Sentence", systemImage: "forward.fill", amount: 1, unit: .sentence, direction: .forward)
            }
            .font(.title2)
            .buttonStyle(.plain)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)

            ViewThatFits {
                HStack {
                    chapterButtons(chapter: chapter, count: chapterCount, spacer: true)
                }
                VStack(alignment: .leading, spacing: 12) {
                    chapterButtons(chapter: chapter, count: chapterCount, spacer: false)
                }
            }
            .font(.subheadline)
        }
    }

    @ViewBuilder
    private func chapterButtons(chapter: Int, count: Int, spacer: Bool) -> some View {
        Button("Previous Chapter", systemImage: "backward.end") {
            seek(amount: 1, unit: .chapter, direction: .backward)
        }
        .disabled(chapter <= 0)
        if spacer { Spacer(minLength: 16) }
        Button {
            seek(amount: 1, unit: .chapter, direction: .forward)
        } label: {
            Label {
                Text("Next Chapter")
            } icon: {
                Image(systemName: "forward.end")
            }
            .labelStyle(TrailingIconLabelStyle())
        }
        .disabled(chapter + 1 >= count)
    }

    /// An icon-only button; the title is what VoiceOver says.
    private func move(
        _ title: LocalizedStringKey, systemImage: String, amount: Int, unit: SeekUnit, direction: SeekDirection
    ) -> some View {
        Button {
            seek(amount: amount, unit: unit, direction: direction)
        } label: {
            Image(systemName: systemImage)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .accessibilityLabel(Text(title))
    }

    private func seek(amount: Int, unit: SeekUnit, direction: SeekDirection) {
        let request = SeekRequest(amount: amount, unit: unit, direction: direction)
        Task { try? await model.services.coordinator.seek(request) }
    }
}

/// "Next Chapter" reads toward its arrow, mirroring "Previous Chapter".
private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.title
            configuration.icon
        }
    }
}
