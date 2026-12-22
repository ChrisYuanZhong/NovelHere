import Listening
import ListeningCoordinator
import ListeningShared
import SwiftUI

/// 听书 (PLAN 10): the book being heard (or a way to the library when none is listened to:
/// a book with no listening position, never listened to or stopped, shows none, decision 68), its
/// buffer and Download for Offline…, the voice and the cloud's health, the Play First notice,
/// the downloads (design-3 §8.2), and the usage of the server voice in use (decision 97:
/// every voice's own is on its page). The voice row, whichever
/// voice it shows, opens 服务器语音 in this tab's own stack: the server voices
/// 设置 links to (the owner's request of 2026-11-29). The stack's path is the model's
/// (`listenPath`): a tapped download notification opens the Downloads list in it
/// (decision 99).
struct ListenView: View {
    @Environment(AppModel.self) private var model
    /// The book whose Download for Offline sheet is up.
    @State private var downloadBook: DownloadSheetBook?
    @State private var showsPlayFirst = false

    var body: some View {
        @Bindable var model = model
        let playing = model.playing
        let notices = PlaybackNotices.shared
        NavigationStack(path: $model.listenPath) {
            List {
                if let book = playing.book, playing.isListened {
                    Section {
                        PlayerNowPlayingCard(book: book)
                        Button {
                            downloadBook = DownloadSheetBook(id: book.bookID)
                        } label: {
                            Label("Download for Offline…", systemImage: "arrow.down.circle")
                        }
                    }
                    if PlayerBufferBar.isShown(in: model) {
                        Section("Buffer") {
                            PlayerBufferBar()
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

                if playing.book != nil || !model.configs.isEmpty {
                    Section {
                        if let voice = playing.voice {
                            NavigationLink(value: ListenDestination.serverVoices) {
                                PlayerVoiceRow(voice: voice)
                            }
                            // The status line's action (design-3 §8.9): the link is the
                            // element VoiceOver and Switch Control reach.
                            .accessibilityActions {
                                if notices.source != nil {
                                    Button("Play First") { showsPlayFirst = true }
                                }
                            }
                        }
                        PlayerCloudStatus()
                    }
                }

                if let notice = notices.shown {
                    Section {
                        PlaybackNoticeBanner(
                            notice: notice, onPlayFirst: { showsPlayFirst = true },
                            onDismiss: { notices.dismiss() })
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }

                PlayerDownloadsSection()

                if let meter = usageInUse {
                    PlayerUsageSection(meter: meter)
                }
            }
            .readableWidth()
            .animation(.default, value: notices.shown?.id)
            .modifier(ListenRowChanges())
            .navigationTitle("Listen")
            .navigationDestination(for: ListenDestination.self) { destination in
                switch destination {
                case .downloads: DownloadsView()
                case .serverVoices: ConfigListView()
                }
            }
        }
        .id(model.listenStack)
        .playbackNoticeUpdates()
        .sheet(item: $downloadBook) { book in
            DownloadSheet(bookID: book.id)
                .withAppEnvironment(model)
        }
        .sheet(isPresented: $showsPlayFirst) {
            PlayFirstSheet()
                .withAppEnvironment(model)
        }
        // design-2 §2.6 F2: showing a book warms the connection its Play would use (a free,
        // keyless check; nothing without consent and a usable cloud voice).
        .task(id: playing.book?.bookID) {
            guard let bookID = playing.book?.bookID else { return }
            await model.prepareToPlay(bookID: bookID, from: "Listen")
        }
    }
}

extension ListenView {
    /// The usage of the server voice playback uses (the one it would buy from next, even
    /// while the on-device voice stands in); nil with none (decision 97).
    private var usageInUse: UsageMeter? {
        let playing = model.playing
        var configID = playing.link.activeConfigID
        if configID == nil, case .cloud(let id, _) = playing.voice { configID = id }
        guard let configID else { return nil }
        return model.usage.first { $0.configIDs.contains(configID) }
    }
}

/// The list's rows move as the book being heard comes and goes and as downloads finish: not
/// before the first contents have been shown, nor under Reduce Motion, as in the library. A
/// modifier of its own, so the list is not made again with every step of a download.
private struct ListenRowChanges: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasShownContents = false

    func body(content: Content) -> some View {
        let animation: Animation? = hasShownContents && !reduceMotion ? .default : nil
        content
            .animation(animation, value: model.playing.isListened)
            .animation(animation, value: model.downloads.unfinished.map(\.id))
            .onChange(of: model.playing.isLoaded && model.downloads.isLoaded, initial: true) { _, isKnown in
                if isKnown { hasShownContents = true }
            }
    }
}

/// The book of a Download for Offline sheet, as `sheet(item:)` wants it.
private struct DownloadSheetBook: Identifiable {
    let id: String
}
