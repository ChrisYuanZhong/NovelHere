import SwiftUI

/// Mini-player shown in the tab view's bottom accessory.
struct MiniPlayerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        if let nowPlaying = model.nowPlaying {
            HStack(spacing: 12) {
                Button {
                    model.selectedTab = .listen
                } label: {
                    titles(for: nowPlaying)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)

                Button(action: model.togglePlayPause) {
                    Label(
                        nowPlaying.isPlaying ? "Pause" : "Play",
                        systemImage: nowPlaying.isPlaying ? "pause.fill" : "play.fill"
                    )
                }
                // Inline (next to the minimised tab bar) only has room for one control.
                if placement != .inline {
                    Button {
                    } label: {
                        Label("Go Forward", systemImage: "goforward")
                    }
                }
            }
            .labelStyle(.iconOnly)
            .padding(.horizontal)
        }
    }

    @ViewBuilder
    private func titles(for nowPlaying: NowPlaying) -> some View {
        if placement == .inline {
            Text(nowPlaying.bookTitle)
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
        } else {
            VStack(alignment: .leading, spacing: 1) {
                Text(nowPlaying.bookTitle)
                    .font(.subheadline.weight(.semibold))
                Text(nowPlaying.chapterTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
        }
    }
}
