import CoreModel
import ListeningContracts
import ListeningCoordinator
import SwiftUI
import UIKit

/// The reading screen (PLAN 4.5, 10): the book on the theme's page, opaque and full screen,
/// as pages that turn as the appearance says (slide, curl, none) or as text that scrolls
/// (Scroll, one chapter at a time; Scroll (Infinite), every chapter joined), running under
/// the Dynamic Island as in Photos, with the status bar hidden. A tap in the middle shows
/// and hides the controls in the standard bars (so their glass is on screen only while they
/// are): close, the chapter's title in a glass capsule, a bookmark here, the appearance,
/// the contents, previous and next chapter, play/pause and the full player. The top bar has
/// no background, blur or edge effect in any page turn: its glass buttons float over the
/// text, as in Photos. With VoiceOver on the bars stay shown, and the text is laid out
/// between them. While the book is read aloud and the user has turned away from it,
/// 回到朗读位置 brings the text back; it sits in the page's footer band, below the text,
/// and goes while a sheet is up. The screen stays on while the appearance says so. In the
/// background, and when memory runs short, the reader lets go of what it can make again.
struct ReaderPage: View {
    @State private var reader: ReaderModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.legibilityWeight) private var legibilityWeight
    @State private var longerSide: CGFloat = 0
    /// Where the reader was when the contents opened (its current entry).
    @State private var contentsPosition: TextPosition?
    @State private var isShowingAppearance = false
    /// The full player, presented here: the root's sheet cannot come up over this cover.
    @State private var isShowingPlayer = false
    /// The bars' buttons are made the first time the controls show, not with the cover:
    /// making them costs the main thread about 35 ms (measured, simulator), which would add
    /// to the cover's own setup and the first chapter's.
    @State private var hasShownControls = false
    /// The reader let go of memory when the app went to the background.
    @State private var isMemoryReleased = false

    init(reader: ReaderModel) {
        _reader = State(initialValue: reader)
    }

    var body: some View {
        let palette = theme.palette
        NavigationStack {
            ZStack {
                surface
                    .ignoresSafeArea()
                    // The whole screen, safe area included, whatever covers it: a keyboard
                    // brought up by the search sheet (it shrank the safe area to 484 points,
                    // seen) changes no picture's size and lays nothing out again.
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        let insets = proxy.safeAreaInsets
                        return max(
                            proxy.size.width + insets.leading + insets.trailing,
                            proxy.size.height + insets.top + insets.bottom)
                    } action: { longerSide = $0 }
                status
            }
            .overlay(alignment: .bottom) { returnToListening }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if hasShownControls { controls }
            }
            .toolbarVisibility(showsControls ? .visible : .hidden, for: .navigationBar, .bottomBar)
            // The top bar floats: no background or blur behind its buttons and title.
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        }
        // The bars and the status over the page read in its colors.
        .environment(\.colorScheme, palette.isDark ? .dark : .light)
        // The status bar comes and goes with the bars, in every page turn (the owner's call);
        // with the bars hidden, scrolling text runs under its place.
        .statusBarHidden(!showsControls)
        .persistentSystemOverlays(showsControls ? .automatic : .hidden)
        .onChange(of: textStyle, initial: true) { _, style in
            // The screen's size is known after the first layout.
            guard longerSide > 0 else { return }
            reader.setStyle(style)
        }
        .onChange(of: theme, initial: true) { _, theme in
            reader.setTheme(theme)
        }
        .onChange(of: reader.appearance.keepsScreenOn, initial: true) { _, keepsOn in
            UIApplication.shared.isIdleTimerDisabled = keepsOn
        }
        .onChange(of: showsControls, initial: true) { _, shows in
            if shows { hasShownControls = true }
        }
        .onChange(of: chrome, initial: true) { _, chrome in
            reader.setChrome(chrome)
        }
        .onChange(of: listeningMark) { _, mark in
            reader.listeningChanged(to: mark)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { reader.saveNow() }
            if phase == .background, !isMemoryReleased {
                isMemoryReleased = true
                reader.releaseMemory(leavingTheScreen: true)
            } else if phase == .active, isMemoryReleased {
                isMemoryReleased = false
                reader.memoryReturned()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            reader.releaseMemory(leavingTheScreen: false)
        }
        // However the reader goes (closed, or replaced by another book from the full player).
        .onDisappear {
            reader.saveNow()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .sheet(isPresented: isShowingContents) {
            if let book = reader.book, let contentsPosition {
                ReaderContentsSheet(reader: reader, book: book, current: contentsPosition)
            }
        }
        .sheet(isPresented: $isShowingAppearance) {
            ReaderAppearanceSheet(reader: reader)
        }
        .sheet(isPresented: $isShowingPlayer) {
            FullPlayerView()
        }
        .sheet(item: $reader.lookUpTerm) { term in
            // The dictionary closes itself with its own button, past SwiftUI's binding:
            // the term is cleared here, or the sheet would come back after the next one.
            LookUpView(term: term)
                .onDisappear { if reader.lookUpTerm?.id == term.id { reader.lookUpTerm = nil } }
        }
        .alert("Couldn't Start Listening", isPresented: isShowingPlaybackError, presenting: reader.playbackError) { _ in
            Button("OK") {}
        } message: { error in
            Text(error.message)
        }
    }

    // MARK: - Content

    /// The scrolling text, or the pages; under Reduce Motion pages that curl slide instead.
    @ViewBuilder
    private var surface: some View {
        let turn = reader.appearance.pageTurn
        if turn.scrolls {
            ScrollReaderView(reader: reader, continuous: turn == .infiniteScroll)
        } else {
            PagedReaderView(reader: reader, turn: turn == .curl && reduceMotion ? .slide : turn)
        }
    }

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

    /// Opaque, not glass: it sits on the page while reading. Centered on the page's footer
    /// band (`PageGeometry.footer`, whose title and number give way to it), between the
    /// text and the home indicator, so it covers no line; while the bars show, on the
    /// bottom bar's top edge, where the footer band is when the bars stay (VoiceOver). Its
    /// type grows with Dynamic Type only as far as that band leaves room.
    @ViewBuilder
    private var returnToListening: some View {
        if showsReturnButton {
            Button("Back to Listening Position", systemImage: "arrow.uturn.down") { reader.returnToListening() }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .fixedSize()
                .frame(height: PageGeometry.footerHeight)
        }
    }

    @ToolbarContentBuilder
    private var controls: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Close", systemImage: "xmark") { reader.close() }
        }
        // The chapter's title in a glass capsule (as Photos shows its date): with no bar
        // background, a bare title would sit on the text. The bar's own shared background
        // does not draw behind a principal item (seen on iOS 27), so the capsule is the
        // title's own, as tall as the bar's buttons. Its type is Photos' (subheadline,
        // semibold) and tightens before it truncates. The bar sizes it (no fixed width), so
        // it takes the room the trailing buttons leave. Tapping it opens the contents at the
        // current chapter (there is no separate Contents button). An untitled chapter (front
        // matter) shows the book's title instead, so the contents stay one tap away; with
        // no title at all there is no capsule (an empty one would float over the text).
        if !capsuleTitle.isEmpty {
            ToolbarItem(placement: .principal) {
                Button { contentsPosition = reader.currentPosition } label: {
                    Text(capsuleTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .allowsTightening(true)
                        .minimumScaleFactor(0.85)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)
                .disabled(!isReading)
                .accessibilityAddTraits(.isHeader)
                .accessibilityHint(Text("Shows the contents"))
            }
            .sharedBackgroundVisibility(.hidden)
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            bookmarkButton
            Button("Appearance", systemImage: "textformat.size") { isShowingAppearance = true }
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

    /// The top bar's title: the chapter's, else the book's (front matter has no chapter title).
    private var capsuleTitle: String {
        reader.chapterTitle.isEmpty ? (reader.book?.metadata.title ?? "") : reader.chapterTitle
    }

    @ViewBuilder
    private var bookmarkButton: some View {
        if reader.isBookmarkedHere {
            Button("Remove Bookmark", systemImage: "bookmark.fill") { Task { await reader.toggleBookmarkHere() } }
        } else {
            Button("Add Bookmark", systemImage: "bookmark") { Task { await reader.toggleBookmarkHere() } }
                .disabled(!isReading)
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

    /// 回到朗读位置 is for the page: not while a sheet covers it, where it could not be
    /// used and its color shows through the sheet's glass like a selected row.
    private var showsReturnButton: Bool {
        reader.showsReturnToListening && !isShowingSheet
    }

    private var isShowingSheet: Bool {
        contentsPosition != nil || isShowingAppearance || isShowingPlayer || reader.lookUpTerm != nil
    }

    private var chrome: ReaderChrome {
        ReaderChrome(barsShown: showsControls, barsPinned: isVoiceOverOn, returnButtonShown: showsReturnButton)
    }

    /// What the chapters' text is set from: a change sets them again.
    private var textStyle: ReaderTextStyle {
        ReaderTextStyle(
            appearance: reader.appearance, palette: theme.palette, language: reader.book?.metadata.language,
            displayScale: displayScale, longerSide: longerSide, importedFonts: reader.app.importedFonts,
            boldText: legibilityWeight == .bold)
    }

    /// The appearance's theme, or the system's appearance's while none is picked.
    private var theme: ReaderTheme {
        reader.appearance.resolvedTheme(systemIsDark: colorScheme == .dark)
    }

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
