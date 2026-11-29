import CoreModel
import ListeningCoordinator
import SwiftUI
import UIKit

/// The reading screen (PLAN 4.5, 10): the chapter's text, opaque and full screen, and the
/// controls a tap shows and hides in the standard bars (so their glass is on screen only
/// while they are): close, the chapter's title, the contents, previous and next chapter,
/// play/pause and the full player. With VoiceOver on they stay shown. While the book is
/// read aloud and the user has scrolled away from it, 回到朗读位置 brings the text back.
struct ReaderPage: View {
    @State private var reader: ReaderModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn
    @Environment(\.scenePhase) private var scenePhase
    @State private var longerSide: CGFloat = 0
    /// Where the reader was when the contents opened (its current entry).
    @State private var contentsPosition: TextPosition?
    /// The full player, presented here: the root's sheet cannot come up over this cover.
    @State private var isShowingPlayer = false
    /// The bars' buttons are made the first time the controls show, not with the cover:
    /// making them costs the main thread about 35 ms (measured, simulator), which would add
    /// to the cover's own setup and the first chapter's.
    @State private var hasShownControls = false

    init(reader: ReaderModel) {
        _reader = State(initialValue: reader)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                ChapterTextView(reader: reader)
                    .ignoresSafeArea()
                status
            }
            .overlay(alignment: .bottom) { returnToListening }
            .navigationTitle(reader.chapterTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if hasShownControls { controls }
            }
            .toolbarVisibility(showsControls ? .visible : .hidden, for: .navigationBar, .bottomBar)
        }
        .statusBarHidden(!showsControls)
        .persistentSystemOverlays(showsControls ? .automatic : .hidden)
        .onGeometryChange(for: CGFloat.self) { max($0.size.width, $0.size.height) } action: { longerSide = $0 }
        .onChange(
            of: StyleInputs(dynamicTypeSize: dynamicTypeSize, displayScale: displayScale, longerSide: longerSide),
            initial: true
        ) { _, inputs in
            // The screen's size is known after the first layout.
            guard inputs.longerSide > 0 else { return }
            reader.setStyle(
                ChapterStyle(
                    sizeCategory: UIContentSizeCategory(inputs.dynamicTypeSize), displayScale: inputs.displayScale,
                    longerSide: inputs.longerSide))
        }
        .onChange(of: showsControls, initial: true) { _, shows in
            if shows { hasShownControls = true }
        }
        .onChange(of: listeningMark) { _, mark in
            reader.listeningChanged(to: mark)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { reader.saveNow() }
        }
        // However the reader goes (closed, or replaced by another book from the full player).
        .onDisappear { reader.saveNow() }
        .sheet(isPresented: isShowingContents) {
            if let book = reader.book, let contentsPosition {
                ReaderContentsView(book: book, current: contentsPosition, choose: reader.go(to:))
            }
        }
        .sheet(isPresented: $isShowingPlayer) {
            FullPlayerView()
        }
        .alert("Couldn't Start Listening", isPresented: isShowingPlaybackError, presenting: reader.playbackError) { _ in
            Button("OK") {}
        } message: { error in
            Text(error.message)
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var status: some View {
        switch reader.phase {
        case .opening:
            ProgressView()
        case .failed(let message):
            ContentUnavailableView("Can't Open the Book", systemImage: "exclamationmark.triangle", description: Text(message))
                .background(.background)
        case .reading:
            EmptyView()
        }
    }

    @ViewBuilder
    private var returnToListening: some View {
        if reader.showsReturnToListening {
            // Opaque, not glass: it sits on the page while reading.
            Button("Back to Listening Position", systemImage: "arrow.uturn.down") { reader.returnToListening() }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .padding(.bottom, 16)
        }
    }

    @ToolbarContentBuilder
    private var controls: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Close", systemImage: "xmark") { reader.close() }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button("Contents", systemImage: "list.bullet") { contentsPosition = reader.currentPosition }
                .disabled(!isReading)
        }
        ToolbarItem(placement: .bottomBar) {
            Button("Previous Chapter", systemImage: "chevron.backward") { reader.goToChapter(reader.chapterIndex - 1) }
                .disabled(!isReading || reader.chapterIndex == 0)
        }
        ToolbarSpacer(.flexible, placement: .bottomBar)
        ToolbarItemGroup(placement: .bottomBar) {
            playPause
            Button("Now Playing", systemImage: "headphones") { isShowingPlayer = true }
                .disabled(reader.app.nowPlaying.book == nil)
        }
        ToolbarSpacer(.flexible, placement: .bottomBar)
        ToolbarItem(placement: .bottomBar) {
            Button("Next Chapter", systemImage: "chevron.forward") { reader.goToChapter(reader.chapterIndex + 1) }
                .disabled(!isReading || reader.chapterIndex + 1 >= reader.chapterCount)
        }
    }

    @ViewBuilder
    private var playPause: some View {
        if reader.isPlayingHere {
            Button("Pause", systemImage: "pause.fill") { Task { await reader.playOrPause() } }
        } else {
            Button("Play", systemImage: "play.fill") { Task { await reader.playOrPause() } }
                .disabled(!isReading)
        }
    }

    // MARK: - State

    private var isReading: Bool { reader.phase == .reading }

    /// Not while the book opens (a moment), so that the cover comes up without them; when
    /// it fails they show, with the close button.
    private var showsControls: Bool {
        if case .failed = reader.phase { return true }
        return reader.isChromeVisible || isVoiceOverOn
    }

    private var listeningMark: ListeningMark? {
        ListeningMark(reader.app.nowPlaying, bookID: reader.bookID)
    }

    private var isShowingContents: Binding<Bool> {
        Binding(get: { contentsPosition != nil }, set: { if !$0 { contentsPosition = nil } })
    }

    private var isShowingPlaybackError: Binding<Bool> {
        Binding(get: { reader.playbackError != nil }, set: { if !$0 { reader.playbackError = nil } })
    }
}

/// What the chapter's type is made from; a change sets the chapter again.
private struct StyleInputs: Equatable {
    var dynamicTypeSize: DynamicTypeSize
    var displayScale: CGFloat
    var longerSide: CGFloat
}
