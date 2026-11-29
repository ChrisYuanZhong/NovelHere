import SwiftUI

struct ListenView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            Group {
                if let nowPlaying = model.nowPlaying {
                    nowPlayingPlaceholder(nowPlaying)
                } else {
                    ContentUnavailableView {
                        Label("Nothing Playing", systemImage: "headphones")
                    } description: {
                        Text("Open a book and start listening. Playback, buffer and usage appear here.")
                    }
                }
            }
            .navigationTitle("Listen")
        }
    }

    private func nowPlayingPlaceholder(_ nowPlaying: NowPlaying) -> some View {
        VStack(spacing: 8) {
            Text(nowPlaying.bookTitle)
                .font(.title2.weight(.semibold))
            Text(nowPlaying.chapterTitle)
                .foregroundStyle(.secondary)
            Button(action: model.togglePlayPause) {
                Label(
                    nowPlaying.isPlaying ? "Pause" : "Play",
                    systemImage: nowPlaying.isPlaying ? "pause.fill" : "play.fill"
                )
                .labelStyle(.iconOnly)
                .font(.largeTitle)
                .padding()
            }
        }
        .multilineTextAlignment(.center)
        .padding()
    }
}

#Preview {
    ListenView()
        .environment(AppModel())
}
