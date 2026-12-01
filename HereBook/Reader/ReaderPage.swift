import CoreModel
import ListeningContracts
import ListeningCoordinator
import SwiftUI
import UIKit

/// The reading screen (PLAN 4.5, 10): the book on the theme's page, opaque and full screen,
/// as pages that turn as the appearance says (slide, curl, none) or as text that scrolls
/// (Scroll, one chapter at a time; Scroll (Infinite), every chapter joined), running under
/// the Dynamic Island as in Photos. A tap in the middle shows and hides the controls (so
/// their glass is on screen only while they are), and the status bar with them, in every
/// page turn. The top bar is the system's navigation bar: close, the chapter's title in a
/// glass capsule that opens the contents, a bookmark here, the appearance; it has no
/// background, blur or edge effect in any page turn: its glass buttons float over the text,
/// as in Photos. The bottom bar is the reader's own glass bar (`ReaderBottomBar`, the one
/// exception to PLAN §10's standard glass): previous and next chapter around play/pause and
/// the full player, whose capsule, held, stretches into the chapter scrubber. While a finger
/// scrubs, nothing else on the screen takes a touch. The cover asks for its page's light or
/// dark, so the status bar, the bars and the sheets read on the page; the theme is resolved
/// against the system's (`systemColorScheme`). With VoiceOver on the bars stay shown, and
/// the text is laid out between them. While the book has a listening sentence (read aloud, or
/// paused there and marked lighter) and no part of it is on screen, 回到朗读位置 brings the text
/// back (requests-5 decisions 40, 41, requests-6 decision 47); it sits in the page's footer band, below
/// the text, or above the bottom bar while that shows, and goes while a sheet is up. The
/// Play First notice (design-3 §8.9; decision 51, PLAN 6.11) takes the same place for its few seconds,
/// unless 回到朗读位置 is there, and its button opens Play First. A theme being made in the
/// appearance sheet (`AppModel.themeDraft`) shows on the page before it is named, and the
/// reader's font becoming usable sets the page again (`ReaderTextStyle.FontUse`). Opening the book warms
/// the connection its Play would use. The screen stays on while the appearance says so. In
/// the background, and when memory runs short, the reader lets go of what it can make again.
struct ReaderPage: View {
    @State private var reader: ReaderModel
    @Environment(\.systemColorScheme) private var systemColorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.legibilityWeight) private var legibilityWeight
    @State private var longerSide: CGFloat = 0
    /// The screen's height and the bottom of its safe area (the home indicator's band),
    /// where the bottom bar and 回到朗读位置 go.
    @State private var screenHeight: CGFloat = 0
    @State private var bottomSafeArea: CGFloat = 0
    /// The screen's width inside its side safe areas, for the title's room.
    @State private var usableWidth: CGFloat = 0
    /// The chapter title's width on one line, untruncated.
    @State private var titleWidth: CGFloat = 0
    /// The bottom bar's top edge on screen, for the text kept clear of it with VoiceOver on.
    @State private var bottomBarTop: CGFloat?
    /// Where the reader was when the contents opened (its current entry).
    @State private var contentsPosition: TextPosition?
    @State private var isShowingAppearance = false
    /// The full player, presented here: the root's sheet cannot come up over this cover.
    @State private var isShowingPlayer = false
    /// Play First, from the notice's button.
    @State private var isShowingPlayFirst = false
    /// The bars' buttons are made a second after the text first shows (or at the first show,
    /// if that comes sooner), not with the cover: making them costs the main thread about
    /// 35 ms (measured, simulator), which would add to the cover's own setup and the first
    /// chapter's.
    @State private var hasShownControls = false
    /// The bars were made in an update before the one that shows them. Made in the update
    /// that shows them, the status bar did not come with them (iOS 27 simulator), and the
    /// Dynamic Island tap had nothing to tap; shown a frame, 100 ms or 1 s after they were
    /// made, without an animation, it did not come either. A tap before the bars are made
    /// makes them, and they fade in 50 ms later with the status bar.
    @State private var areBarsMade = false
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
                    .onGeometryChange(for: ScreenMetrics.self) { proxy in
                        let insets = proxy.safeAreaInsets
                        return ScreenMetrics(
                            width: proxy.size.width + insets.leading + insets.trailing,
                            height: proxy.size.height + insets.top + insets.bottom, bottomSafeArea: insets.bottom,
                            usableWidth: proxy.size.width)
                    } action: { metrics in
                        longerSide = max(metrics.width, metrics.height)
                        screenHeight = metrics.height
                        usableWidth = metrics.usableWidth
                        bottomSafeArea = metrics.bottomSafeArea
                    }
                status
            }
            .overlay(alignment: .bottom) { bottomControls }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if hasShownControls { controls }
            }
            .toolbarVisibility(showsControls ? .visible : .hidden, for: .navigationBar)
            // The top bar floats: no background or blur behind its buttons and title.
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        }
        // The cover reads in the page's light or dark: the status bar (which an environment
        // value never reached), the bars, and the sheets presented from here.
        .preferredColorScheme(palette.isDark ? .dark : .light)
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
        .onChange(of: wantsControls, initial: true) { _, wants in
            if wants { hasShownControls = true }
        }
        // The bars show from a later update than the one that made them, in an animation
        // as a tap's (`surfaceTapped`): the status bar comes only so.
        .task(id: hasShownControls) {
            guard hasShownControls, !areBarsMade else { return }
            try? await Task.sleep(for: .milliseconds(50))
            withAnimation(.easeInOut(duration: 0.2)) { areBarsMade = true }
        }
        // The bars are made a second after the text first shows, while they are hidden, so
        // that the first tap shows them at once.
        .task(id: isReading) {
            guard isReading, !hasShownControls else { return }
            try? await Task.sleep(for: .seconds(1))
            hasShownControls = true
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
        // Opening the book warms the connection its Play would use (design-2 §2.6 F2).
        .task(id: reader.bookID) {
            await reader.prepareToPlay()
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
        .sheet(isPresented: $isShowingPlayFirst) {
            PlayFirstSheet()
        }
        // The Play First notice's feed: the snapshot's notice, and whether VoiceOver or
        // Switch Control keeps it up until dismissed.
        .playbackNoticeUpdates()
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

    /// 回到朗读位置 over the bottom bar. The bar is made the first time the controls show
    /// and then kept, faded out, untouchable and hidden from VoiceOver while they are
    /// hidden (design.md §1.2's keep-alive fallback: making it at each show cost more than a
    /// 120 Hz frame, measured). It sits where the system's bottom bar sat, its bottom 6
    /// points into the home indicator's band; with the bars hidden the button sits in the
    /// page's footer band.
    private var bottomControls: some View {
        ZStack(alignment: .bottom) {
            if hasShownControls {
                ReaderBottomBar(reader: reader) { isShowingPlayer = true }
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { bottomBarTop = $0 }
                    .padding(.bottom, barBottomPadding)
                    .opacity(showsControls ? 1 : 0)
                    .allowsHitTesting(showsControls)
                    .accessibilityHidden(!showsControls)
            }
            // 8 points between the button's capsule and the bar: the button is drawn 5
            // points past its 18-point band on either side.
            returnToListening
                .padding(.bottom, footerBandBottom)
            // The notice's card sits on the same line, 8 points above the bar, growing upward.
            playbackNotice
                .padding(.horizontal, 16)
                .padding(.bottom, showsControls ? barBottomPadding + ReaderBottomBar.circleSize + 8 : footerBandBottom)
        }
        .animation(.default, value: shownNotice?.id)
        .ignoresSafeArea(.container, edges: .bottom)
    }

    /// From the screen's bottom edge to the footer band's bottom (回到朗读位置's line): above
    /// the bottom bar while it shows, else the page's own footer band.
    private var footerBandBottom: CGFloat {
        showsControls
            ? barBottomPadding + ReaderBottomBar.circleSize + 13 : max(bottomSafeArea, PageGeometry.minimumBottomPadding)
    }

    /// From the screen's bottom edge to the bottom bar's: 28 points over a 34-point home
    /// indicator band, as the system's bar.
    private var barBottomPadding: CGFloat {
        max(bottomSafeArea - 6, PageGeometry.minimumBottomPadding)
    }

    /// Opaque, not glass: it sits on the page while reading. Centered on the page's footer
    /// band (`PageGeometry.footer`, whose title and number give way to it), between the
    /// text and the home indicator, so it covers no line; while the bars show, just above
    /// the bottom bar. Its type grows with Dynamic Type only as far as that band leaves
    /// room. It shows while a finger scrubs but takes no touch: the scrub holds the text.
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
                .allowsHitTesting(!reader.isScrubbing)
        }
    }

    /// The Play First notice (design-3 §8.9; decision 51, PLAN 6.11): opaque, for its few seconds (until
    /// dismissed under VoiceOver or Switch Control), in the footer band; 回到朗读位置 wins
    /// that place, and neither shows while a sheet is up. Not while a finger scrubs.
    @ViewBuilder
    private var playbackNotice: some View {
        if let notice = shownNotice {
            PlaybackNoticeBanner(
                notice: notice, onPlayFirst: { isShowingPlayFirst = true }, onDismiss: { PlaybackNotices.shared.dismiss() }
            )
            .allowsHitTesting(!reader.isScrubbing)
        }
    }

    /// The notice the reader shows now: none while 回到朗读位置 or a sheet is up.
    private var shownNotice: SourceNotice? {
        guard !showsReturnButton, !isShowingSheet else { return nil }
        return PlaybackNotices.shared.shown
    }

    /// The top bar. While a finger scrubs, none of its items takes a touch, so a second
    /// finger opens nothing.
    @ToolbarContentBuilder
    private var controls: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Close", systemImage: "xmark") { reader.close() }
                .allowsHitTesting(!reader.isScrubbing)
        }
        // The chapter's title in a glass capsule (as Photos shows its date): with no bar
        // background, a bare title would sit on the text. The bar's own shared background
        // does not draw behind a principal item (seen on iOS 27), so the capsule is the
        // title's own, as tall as the bar's buttons. Its type is Photos' (subheadline,
        // semibold) and tightens before it truncates. There is no fixed width: it is as wide
        // as its title, up to the room the side buttons leave. The bar alone gave it that room
        // in portrait but only about 180 points in landscape (seen on iOS 27), so it asks for
        // its title's width, capped at the room between the side groups. Tapping it opens the
        // contents at the current chapter (there is no separate Contents button), so it is
        // always there: an untitled chapter (front matter) shows the book's title, and a book
        // with no title either shows "Contents". A control, not a heading: VoiceOver reads
        // "Contents", the title, "button".
        ToolbarItem(placement: .principal) {
            Button { contentsPosition = reader.currentPosition } label: {
                Text(capsuleTitle)
                    .font(Self.titleFont)
                    .lineLimit(1)
                    .allowsTightening(true)
                    .minimumScaleFactor(0.85)
                    .frame(minWidth: min(titleWidth, titleRoom))
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .contentShape(.capsule)
                    .background {
                        Text(capsuleTitle)
                            .font(Self.titleFont)
                            .fixedSize()
                            .hidden()
                            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { titleWidth = $0 }
                    }
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .disabled(!isReading)
            .allowsHitTesting(!reader.isScrubbing)
            .accessibilityLabel(Text("Contents"))
            .accessibilityValue(Text(capsuleTitle))
            .accessibilityHint(Text("Shows the contents"))
            .accessibilityInputLabels([Text("Contents"), Text(capsuleTitle)])
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItemGroup(placement: .topBarTrailing) {
            bookmarkButton
                .allowsHitTesting(!reader.isScrubbing)
            Button("Appearance", systemImage: "textformat.size") { isShowingAppearance = true }
                .allowsHitTesting(!reader.isScrubbing)
        }
    }

    static let titleFont = Font.subheadline.weight(.semibold)

    /// The most the title may ask for: the width between the top bar's side groups (the
    /// trailing one, two buttons in a glass group, is the wider: about 120 points with its
    /// margin), less the capsule's padding.
    private var titleRoom: CGFloat {
        max(usableWidth - 2 * 136 - 24, 0)
    }

    /// The top bar's title: the chapter's, else the book's (front matter has no chapter
    /// title), else "Contents".
    private var capsuleTitle: String {
        if !reader.chapterTitle.isEmpty { return reader.chapterTitle }
        if let title = reader.book?.metadata.title, !title.isEmpty { return title }
        return String(localized: "Contents")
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

    // MARK: - State

    private var isReading: Bool { reader.phase == .reading }

    /// 回到朗读位置 (requests-5 decision 41, requests-6 decision 47), playing or paused, while
    /// no part of the listening sentence is on screen, and only for the page: not while a
    /// sheet covers it, where it could not be used and its color shows through the sheet's
    /// glass like a selected row.
    private var showsReturnButton: Bool {
        ReturnToListening.isShown(listening: reader.listening, isOnScreen: reader.listeningOnScreen, isShowingSheet: isShowingSheet)
    }

    private var isShowingSheet: Bool {
        contentsPosition != nil || isShowingAppearance || isShowingPlayer || isShowingPlayFirst || reader.lookUpTerm != nil
    }

    private var chrome: ReaderChrome {
        let barInset = showsControls ? bottomBarTop.map { max(screenHeight - $0, 0) } ?? 0 : 0
        return ReaderChrome(
            barsShown: showsControls, barsPinned: isVoiceOverOn, returnButtonShown: showsReturnButton,
            pinnedBottomInset: isVoiceOverOn ? barInset : 0, bottomBarInset: barInset, sheetShown: isShowingSheet)
    }

    /// What the chapters' text is set from: a change sets them again.
    private var textStyle: ReaderTextStyle {
        let app = reader.app
        let font = ReaderTextStyle.FontUse(
            reader.appearance.font, imported: app.importedFonts, isUsable: { app.fontDownloads.isUsable($0) })
        return ReaderTextStyle(
            appearance: reader.appearance, palette: theme.palette, language: reader.book?.metadata.language,
            displayScale: displayScale, longerSide: longerSide, font: font, boldText: legibilityWeight == .bold)
    }

    /// The theme being made in the appearance sheet, shown before it is named (design-2
    /// §4.4); else the appearance's theme, or the system's appearance's while none is picked
    /// (the system's as read outside the cover, which asks for the page's own; §9).
    private var theme: ReaderTheme {
        reader.app.themeInEffect(systemIsDark: systemColorScheme == .dark)
    }

    /// Not while the book opens (a moment), so that the cover comes up without them; when
    /// it fails they show, with the close button. Only once they were made (`areBarsMade`).
    private var showsControls: Bool {
        wantsControls && areBarsMade
    }

    private var wantsControls: Bool {
        if case .failed = reader.phase { return true }
        return reader.isChromeVisible || isVoiceOverOn
    }

    private var listeningMark: ListeningMark? {
        ListeningMark.shown(in: reader.app.nowPlaying, bookID: reader.bookID, stored: reader.storedListening)
    }

    private var isShowingContents: Binding<Bool> {
        Binding(get: { contentsPosition != nil }, set: { if !$0 { contentsPosition = nil } })
    }

    private var isShowingPlaybackError: Binding<Bool> {
        Binding(get: { reader.playbackError != nil }, set: { if !$0 { reader.playbackError = nil } })
    }
}

/// The screen's size, safe area included, and the bottom of its safe area.
nonisolated private struct ScreenMetrics: Equatable, Sendable {
    var width: CGFloat
    var height: CGFloat
    var bottomSafeArea: CGFloat
    /// The width inside the side safe areas.
    var usableWidth: CGFloat
}
