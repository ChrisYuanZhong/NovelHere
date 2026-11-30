import Listening
import ListeningCoordinator
import SwiftUI

/// The full player, a sheet over the root (PLAN 10): cover, book and chapter, the time in
/// the chapter, every move (sentence, 15 s, chapter), speed (a popover, design-2 §1.10) and
/// sleep timer, the voice and the cloud's health with the retry tap, the buffer bar, the
/// last failed command, and the way into the reader. The Play First notice shows under the
/// transport controls and the "From download" status line under the voice (FINAL v4;
/// design-3 §8.9); both open Play First. The voice row opens 语音配置 in the sheet's own
/// stack, as 听书's does (requests-4 decision 29); Back returns to the player.
struct FullPlayerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var detent = PresentationDetent.large
    /// The book to show in the reader once this sheet is gone: the reader is a full-screen
    /// cover of the same root, which cannot come up while the sheet is still on screen.
    @State private var readerBookID: String?
    @State private var showsPlayFirst = false

    var body: some View {
        NavigationStack {
            Group {
                if let book = model.nowPlaying.book {
                    player(book)
                } else {
                    ContentUnavailableView("Nothing Playing", systemImage: "headphones")
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
                if let book = model.nowPlaying.book {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Open in Reader", systemImage: "book") {
                            readerBookID = book.bookID
                            dismiss()
                        }
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .playbackNoticeUpdates()
        .sheet(isPresented: $showsPlayFirst) {
            PlayFirstSheet()
        }
        // design-2 §2.6 F2: showing a book warms the connection its Play would use (a free,
        // keyless check; nothing without consent and a usable cloud voice).
        .task(id: model.nowPlaying.book?.bookID) {
            guard let bookID = model.nowPlaying.book?.bookID else { return }
            await model.prepareToPlay(bookID: bookID, from: "Full player")
        }
        .onDisappear {
            guard let bookID = readerBookID else { return }
            readerBookID = nil
            Task { await model.openReader(bookID: bookID) }
        }
    }

    private func player(_ book: OpenBook) -> some View {
        let snapshot = model.nowPlaying
        return ScrollView {
            VStack(spacing: 24) {
                // At the medium detent the controls come first; the cover needs the room.
                if detent == .large {
                    BookCoverView(bookID: book.bookID, side: 220)
                }

                VStack(spacing: 4) {
                    Text(verbatim: book.title)
                        .font(.title3.weight(.semibold))
                    if let author = book.author, !author.isEmpty {
                        Text(verbatim: author)
                            .foregroundStyle(.secondary)
                    }
                    if let subtitle = PlayerStateText.subtitle(snapshot) {
                        Text(verbatim: subtitle)
                            .foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.center)

                PlayerChapterProgress(snapshot: snapshot)

                PlayerTransportControls()

                if let notice = PlaybackNotices.shared.shown {
                    PlaybackNoticeBanner(
                        notice: notice, onPlayFirst: { showsPlayFirst = true },
                        onDismiss: { PlaybackNotices.shared.dismiss() })
                }

                // Side by side while both fit on one line each; stacked at the largest text
                // sizes.
                ViewThatFits {
                    HStack(spacing: 12) {
                        PlayerSpeedButton()
                        PlayerSleepTimerMenu()
                    }
                    VStack(spacing: 12) {
                        PlayerSpeedButton()
                        PlayerSleepTimerMenu()
                    }
                }
                .buttonStyle(.bordered)

                if let error = snapshot.lastError {
                    Label(error.message, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                VStack(alignment: .leading, spacing: 16) {
                    Divider()
                    if let voice = snapshot.voice {
                        voiceLink(voice)
                    }
                    PlayerCloudStatus()
                    if PlayerBufferBar.isShown(in: model) {
                        PlayerBufferBar(level: snapshot.buffer)
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 24)
            .animation(.default, value: PlaybackNotices.shared.shown?.id)
        }
    }

    /// The voice heard, as the way into 语音配置 (the configurations 听书's row and 设置
    /// open), with a chevron like a list's navigation row. The link carries the status
    /// line's "Play First" action (design-3 §8.9), as 听书's does.
    private func voiceLink(_ voice: VoiceInUse) -> some View {
        NavigationLink {
            ConfigListView()
        } label: {
            HStack(spacing: 12) {
                PlayerVoiceRow(voice: voice)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityActions {
            if PlaybackNotices.shared.source != nil {
                Button("Play First") { showsPlayFirst = true }
            }
        }
    }
}
