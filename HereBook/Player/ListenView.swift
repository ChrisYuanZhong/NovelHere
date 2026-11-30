import Listening
import ListeningCoordinator
import SwiftUI

/// 听书 (PLAN 10): the book being heard (or a way to the library when none is open), its
/// buffer, the voice and the cloud's health, and the usage meter of every key. The voice row,
/// whichever voice it shows, opens 语音配置 in this tab's own stack: the cloud voice
/// configurations 设置 links to (the owner's request of 2026-11-29). Buffering jobs join this
/// screen with proactive buffering (PLAN 9), a later milestone.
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
                        if let voice = snapshot.voice {
                            NavigationLink {
                                ConfigListView()
                            } label: {
                                PlayerVoiceRow(voice: voice)
                            }
                        }
                        PlayerCloudStatus()
                    }
                }

                ForEach(model.usage) { meter in
                    PlayerUsageSection(meter: meter)
                }
            }
            .navigationTitle("Listen")
        }
        // design-2 §2.6 F2: showing a book warms the connection its Play would use (a free,
        // keyless check; nothing without consent and a usable cloud voice).
        .task(id: snapshot.book?.bookID) {
            guard let bookID = snapshot.book?.bookID else { return }
            await model.prepareToPlay(bookID: bookID, from: "Listen")
        }
    }
}
