import Listening
import ListeningCoordinator
import SwiftUI

/// 听书 (PLAN 10): the book being heard (or a way to the library when none is open), its
/// buffer, the voice and the cloud's health, and the usage meter of every key. Buffering
/// jobs join this screen with proactive buffering (PLAN 9), a later milestone.
struct ListenView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let snapshot = model.nowPlaying
        NavigationStack {
            List {
                if let book = snapshot.book {
                    Section {
                        PlayerNowPlayingCard(book: book)
                    }
                    if PlayerBufferBar.isShown(in: model) {
                        Section("Buffer") {
                            PlayerBufferBar(level: snapshot.buffer)
                        }
                    }
                } else {
                    Section {
                        ContentUnavailableView {
                            Label("Nothing Playing", systemImage: "headphones")
                        } description: {
                            Text("Choose a book in the library to listen to it.")
                        } actions: {
                            Button("Go to Library") {
                                model.selectedTab = .library
                            }
                        }
                    }
                }

                if snapshot.book != nil || !model.configs.isEmpty {
                    Section {
                        PlayerCloudStatus()
                    }
                }

                ForEach(model.usage) { meter in
                    PlayerUsageSection(meter: meter)
                }
            }
            .navigationTitle("Listen")
        }
    }
}
