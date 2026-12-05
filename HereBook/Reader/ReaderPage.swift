import CoreModel
import ListeningContracts
import ListeningCoordinator
import OSLog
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
/// exception to PLAN §10's standard glass): previous and next chapter around play/pause, Stop
/// (while the book has listening progress, decision 68) and the full player, whose capsule,
/// held, stretches into the chapter scrubber. The headphones
/// open the full player compact, over the lower part of the text, which keeps the sentence
/// read aloud above it (requests-10 decisions 64, 65); under it the reader stays usable (the
/// compact sheet is nonmodal), and anything the reader presents of its own (Contents,
/// Appearance, Look Up, an alert, closing the book) first closes the player, one sheet at a
/// time (addendum A5, `PlayerOverReader`). While a finger
/// scrubs, nothing else on the screen takes a touch. The cover asks for its page's light or
/// dark, so the status bar, the bars and the sheets read on the page; the theme is resolved
/// against the system's (`systemColorScheme`). With VoiceOver on the bars stay shown, and
/// the text is laid out between them. A Stop of this book anywhere in the app takes its marks
/// away at once (decision 68). While the book has a listening sentence (read aloud, or
/// paused there and marked lighter) and no part of it is on screen, 回到朗读位置 brings the text
/// back (requests-5 decisions 40, 41, requests-6 decision 47); it sits in the page's footer band, below
/// the text, or above the bottom bar while that shows, or just above the compact player, and
/// goes while any other sheet is up. The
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
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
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
    /// The bottom bar's swipe up (decision 82): the panel it pulls, the opening of the book
    /// for listening it starts, the handing over to the sheet.
    @State private var pull = PlayerPull()
    @State private var pullOpening: Task<Void, Never>?
    @State private var pullEnding: Task<Void, Never>?
    /// The sheet a pull presents comes hidden and shows as the panel goes; a closing one
    /// goes hidden as the panel comes.
    @State private var playerReveal = PlayerSheetReveal()
    /// The bar's capsule as it stands: what the player closes back into (nil with VoiceOver).
    @State private var barCapsule: PlayerPullSource?
    /// The height the full player opens at: compact over the text (requests-10 decision 65).
    @State private var playerOpening = PlayerDetent.compact
    /// The player's height while it is up, from its opening until its dismissal has
    /// finished; nil otherwise. At compact the reader stays usable under it (addendum A5).
    @State private var playerDetent: PlayerDetent?
    /// The player sheet's top on screen, in whole points, for 回到朗读位置 above it: read only by
    /// the button's line, so the sheet's moves do not draw the page again.
    @State private var playerSheet = PlayerSheetPlacement()
    /// A drag of the sheet the panel follows (`sheetDragBegan`).
    @State private var sheetDrag = PlayerSheetDrag()
    /// The player sheet's drawn top and its layout's share of the large height, for the
    /// dimming drawn here (`playerDim`); nil and 0 with no sheet.
    @State private var playerSheetTop: CGFloat?
    @State private var playerTravel: CGFloat = 0
    /// What a reader action asked for while the player was up: it comes once the player's
    /// dismissal has finished (one sheet at a time).
    @State private var afterPlayer: AfterPlayer?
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
        // Under the player above compact the reader is covered, as under a modal sheet.
        .accessibilityHidden(playerDim > 0)
        // The cover reads in the page's light or dark: the status bar (which an environment
        // value never reached), the bars, and the sheets presented from here.
        .preferredColorScheme(palette.isDark ? .dark : .light)
        // The reader dims itself under the player above compact (`playerDim`): the system's
        // dimming came out green over this cover. It takes the reader's touches there, as the
        // system's did; a tap on it does nothing, as on the system's at large.
        .overlay {
            if canPullPlayer {
                let dim = playerDim
                Color.black
                    .opacity(dim)
                    .ignoresSafeArea()
                    .allowsHitTesting(dim > 0)
                    .accessibilityHidden(true)
            }
        }
        // The bar's pull (decision 82): its panel, with the player laid out ahead of time,
        // outside the navigation stack, as the player has one of its own.
        .overlay {
            if hasShownControls, canPullPlayer, isReading, usableWidth > 0, screenHeight > 0 {
                PlayerPullPanel(pull: pull, screen: CGSize(width: usableWidth, height: screenHeight), reveal: playerReveal)
            }
        }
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
        // A swipe down that lets the player go closes it into the bar, as its close button
        // does (a closure made with what decides it as it is now).
        .onChange(of: closeEnvironment, initial: true) {
            playerReveal.onSwipedAway = { frame in closePlayerIntoBar(swiped: frame) }
            playerReveal.onDragBegan = { frame, rest in sheetDragBegan(frame, rest: rest) }
            playerReveal.onDragMoved = { dy in pull.move(to: sheetDrag.start + dy) }
            playerReveal.onDragEnded = { velocity, cancelled in sheetDragEnded(velocity: velocity, cancelled: cancelled) }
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
        #if DEBUG
        // -HBOpenReaderPlayer: the player opens as the headphones open it, once per launch.
        .task(id: isReading) {
            guard isReading, let opening = DebugLaunch.readerPlayerOpening(.standard) else { return }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, isReading, !isShowingSheet else { return }
            if !reader.isChromeVisible { reader.surfaceTapped() }
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, !isShowingSheet else { return }
            openPlayer(opening)
        }
        #endif
        .onChange(of: chrome, initial: true) { _, chrome in
            reader.setChrome(chrome)
        }
        // Look Up and the playback error come from the reader's own state: with the player
        // up, it closes first, and they come once it is gone (one sheet at a time).
        .onChange(of: reader.lookUpTerm?.id) { _, id in
            if id != nil { closePlayerForPresentation() }
        }
        .onChange(of: reader.playbackError != nil) { _, hasError in
            if hasError { closePlayerForPresentation() }
        }
        .onChange(of: listeningMark) { _, mark in
            reader.listeningChanged(to: mark)
        }
        // Any Stop in the app of this book (decision 68): its marks go at once, whatever the
        // mirror still says.
        .onChange(of: reader.app.listeningStop) { _, stop in
            if stop?.bookID == reader.bookID { reader.listeningStopped() }
        }
        // Sleep Timer on the Home Screen icon's menu (decision 78): the player, where the
        // timer counts down, unless another sheet is up (one sheet at a time).
        .onChange(of: reader.app.readerPlayerRequest) {
            if !isShowingSheet { presentPlayer(nil) }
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
            // The reveal outlives the page in the sheet's coordinator: let go of the page.
            playerReveal.onSwipedAway = nil
            playerReveal.onDragBegan = nil
            playerReveal.onDragMoved = nil
            playerReveal.onDragEnded = nil
            playerReveal.setDetent = nil
        }
        .sheet(isPresented: isShowingContents) {
            if let book = reader.book, let contentsPosition {
                ReaderContentsSheet(reader: reader, book: book, current: contentsPosition)
            }
        }
        .sheet(isPresented: $isShowingAppearance) {
            ReaderAppearanceSheet(reader: reader)
        }
        // The player reports the frame it covers, so the text the voice reads stays above it,
        // and its height: at compact it is nonmodal and the reader stays usable (addendum A5).
        .sheet(isPresented: $isShowingPlayer, onDismiss: playerDismissed) {
            FullPlayerView(
                opening: playerOpening, screenHeight: screenHeight, isNonmodalAtCompact: true,
                drawsOwnDimming: true,
                onSheetFrame: { frame in
                    sheetDrag.lastFrame = frame
                    sheetFrameReported(frame)
                },
                onDetentChange: { detent in
                    sheetDrag.detent = detent
                    if playerDetent != nil { playerDetent = detent }
                },
                onTravelChange: { travel in
                    if playerDetent != nil { playerTravel = travel }
                },
                reveal: playerReveal,
                onClose: { bookID in
                    // Open in Reader for this book: the reader is here already.
                    guard bookID == nil || bookID == reader.bookID else { return false }
                    return closePlayerIntoBar()
                })
        }
        .sheet(isPresented: $isShowingPlayFirst) {
            PlayFirstSheet()
        }
        // The Play First notice's feed: the snapshot's notice, and whether VoiceOver or
        // Switch Control keeps it up until dismissed.
        .playbackNoticeUpdates()
        .sheet(item: lookUpTerm) { term in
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
    /// 120 Hz frame, measured), and likewise while the player is up at any height (at compact
    /// its glass would show through the sheet's, and VoiceOver would reach its buttons under
    /// it; a pull's large sheet comes over it), in place, so the band the text follows in does
    /// not change. It sits where the system's
    /// bottom bar sat, its bottom 6 points into the home indicator's band; with the bars
    /// hidden the button sits in the page's footer band.
    private var bottomControls: some View {
        ZStack(alignment: .bottom) {
            if hasShownControls {
                let showsBar = showsControls && playerDetent == nil
                ReaderBottomBar(reader: reader, pull: pull, canPullPlayer: canPullPlayer) { source in
                    showPlayer(from: source)
                } pullsPlayer: { source, top in
                    pullBegan(source, top: top)
                } letsPullGo: { velocity in
                    pullLetGo(velocity: velocity)
                } capsuleChanged: { source in
                    barCapsule = source
                }
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { bottomBarTop = $0 }
                    .padding(.bottom, barBottomPadding)
                    .opacity(showsBar ? 1 : 0)
                    // A swipe up keeps its touch to the lift even if the bars hide meanwhile.
                    .allowsHitTesting(showsBar || pull.isDragging)
                    .accessibilityHidden(!showsBar)
                    // At once when a pull's sheet takes the panel's place over it.
                    .animation(pull.isActive ? nil : .easeInOut(duration: 0.2), value: playerDetent == nil)
            }
            // 8 points between the button's capsule and the bar: the button is drawn 5
            // points past its 18-point band on either side. Over the compact player, just above
            // the sheet (addendum A5).
            ReturnButtonLine(
                sheet: playerSheet, isAbovePlayer: isUsableUnderPlayer, screenHeight: screenHeight,
                footerBottom: footerBandBottom
            ) {
                returnToListening
            }
            // The notice's card sits on the same line, just above the bar, growing upward.
            playbackNotice
                .padding(.horizontal, 16)
                .padding(
                    .bottom,
                    showsControls ? barBottomPadding + ReaderBottomBar.circleSize + ReaderBottomBar.gapAbove : footerBandBottom)
        }
        .animation(.default, value: shownNotice?.id)
        .ignoresSafeArea(.container, edges: .bottom)
    }

    /// From the screen's bottom edge to the footer band's bottom (回到朗读位置's line): above
    /// the bottom bar while it shows, else the page's own footer band.
    private var footerBandBottom: CGFloat {
        showsControls
            ? barBottomPadding + ReaderBottomBar.circleSize + ReaderBottomBar.gapAbove
                + PlayerOverReader.returnButtonOverhang
            : max(bottomSafeArea, PageGeometry.minimumBottomPadding)
    }

    /// From the screen's bottom edge to the bottom bar's: into the home indicator's band as
    /// the system's bar (`ReaderBottomBar.homeIndicatorOverlap`).
    private var barBottomPadding: CGFloat {
        max(bottomSafeArea - ReaderBottomBar.homeIndicatorOverlap, PageGeometry.minimumBottomPadding)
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
            Button("Close", systemImage: "xmark") { present(.close) }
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
            Button { present(.contents) } label: {
                Text(capsuleTitle)
                    .font(Self.titleFont)
                    .lineLimit(1)
                    .allowsTightening(true)
                    .minimumScaleFactor(0.85)
                    .frame(minWidth: min(titleWidth, titleRoom))
                    .padding(.horizontal, Self.titlePadding)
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
            Button("Appearance", systemImage: "textformat.size") { present(.appearance) }
                .allowsHitTesting(!reader.isScrubbing)
        }
    }

    static let titleFont = Font.subheadline.weight(.semibold)

    /// The most the title may ask for: the width the top bar leaves it, from the leading
    /// group (Close) to the trailing one (two buttons in a glass group), less the gaps beside
    /// it and the capsule's own padding. The system bar places the title just after the
    /// leading group, not centered (iOS 27.2).
    private var titleRoom: CGFloat {
        max(
            usableWidth - Self.topBarLeadingExtent - Self.topBarTrailingExtent - 2 * Self.topBarItemGap
                - 2 * Self.titlePadding, 0)
    }

    /// The top bar's side groups from the screen's edges, margins included, and the gap
    /// between groups (measured, iPhone 18 Pro simulator, iOS 27.2: Close 16 to 60 points,
    /// the trailing group 121 points in, the title 12 points after Close). Bar items keep
    /// their size whatever the text size.
    private static let topBarLeadingExtent: CGFloat = 60
    private static let topBarTrailingExtent: CGFloat = 121
    private static let topBarItemGap: CGFloat = 12
    /// The title capsule's padding on each side.
    private static let titlePadding: CGFloat = 12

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

    // MARK: - The player

    /// The headphones (requests-10 decision 65): the reader's book is opened for listening
    /// when no book with a listening position is (`openForReader`, decision 68), then the
    /// full player, compact over the text, and the listening sentence brought above it once
    /// the sheet settles when the reader wants that (`playerWillOpen`). On an iPad at full
    /// width the sheet is a form sheet, which has no heights: it opens large, as before.
    private func openPlayer(_ opening: PlayerDetent? = nil) {
        Task {
            await reader.app.openForReader(bookID: reader.bookID)
            presentPlayer(opening)
        }
    }

    /// `animated` false: the sheet comes at once where a pull's panel came to rest
    /// (decision 82).
    private func presentPlayer(_ opening: PlayerDetent?, animated: Bool = true) {
        guard !isShowingPlayer else { return }
        let opening = opening ?? (horizontalSizeClass == .regular ? .large : .compact)
        playerOpening = opening
        playerDetent = opening
        reader.playerWillOpen()
        var transaction = Transaction()
        transaction.disablesAnimations = !animated
        withTransaction(transaction) { isShowingPlayer = true }
    }

    // MARK: - The bar's pull (decision 82)

    /// Whether the bar's swipe up pulls the player's panel with the finger: where the sheet
    /// has its compact height and the panel was matched to it (`PlayerPullGeometry
    /// .isAvailable`: an iPhone in portrait).
    private var canPullPlayer: Bool {
        PlayerPullGeometry.isAvailable(horizontalSizeClass: horizontalSizeClass, verticalSizeClass: verticalSizeClass)
    }

    /// The headphones: the player comes out of the capsule as a pull's would, to compact
    /// (`expandPlayer`), where the panel can show; else (no panel here, Reduce Motion,
    /// VoiceOver's longer capsule) the sheet slides up as before.
    private func showPlayer(from source: PlayerPullSource?) {
        guard let source, canPullPlayer, !reduceMotion, hasShownControls, isReading, !isShowingPlayer,
              !pull.isActive, let geometry = pullGeometry(source) else {
            openPlayer()
            return
        }
        pull.expand(geometry, to: .compact)
        let bookID = reader.bookID
        let opening = Task { await reader.app.openForReader(bookID: bookID) }
        pullOpening = opening
        Task {
            // The book is the one the preview shows before the panel opens, and the panel has
            // been drawn on the capsule, where its way starts.
            await opening.value
            await DisplayFrame.next()
            guard pull.settling == .compact, pull.geometry == geometry else { return }
            settlePull(.compact, top: geometry.top(for: .compact), animation: PlayerPullLook.expand)
        }
    }

    /// The pull's shapes for the heights the sheet would have now, out of `source`.
    private func pullGeometry(_ source: PlayerPullSource) -> PlayerPullGeometry? {
        // Before the page's width is known there is no screen to shape the panel for.
        guard screenHeight > 0, usableWidth > 0 else { return nil }
        return .forPlayerSheet(
            capsule: source.frame,
            screen: CGSize(width: usableWidth, height: screenHeight),
            dynamicTypeSize: dynamicTypeSize, bottomInset: bottomSafeArea,
            symbols: source.symbols, itemWidth: source.itemWidth)
    }

    /// The dimming under the player sheet: the panel's at the same top (`PlayerPullGeometry
    /// .dim`), so the two meet with no step: none at compact, `largeDim` at large, and as the
    /// sheet leaves (its layout stays large as it slides away), with its top.
    private var playerDim: CGFloat {
        guard !pull.isActive, playerDetent != nil, let top = playerSheetTop,
              let geometry = pullGeometry(PlayerPullSource(frame: CGRect(x: 0, y: screenHeight, width: 0, height: 0)))
        else { return 0 }
        let share = PlayerPullGeometry.sheetShare(top: top, compactTop: geometry.compactTop, largeTop: geometry.largeTop)
        return PlayerPullGeometry.largeDim * min(share, playerTravel)
    }

    /// A swipe up began on the capsule: the panel comes out of it, laid out for the heights
    /// the sheet would have now, and the book is opened for listening meanwhile, as the
    /// headphones open it.
    private func pullBegan(_ source: PlayerPullSource, top: CGFloat) {
        guard !isShowingPlayer, !pull.isActive, let geometry = pullGeometry(source) else { return }
        pull.begin(geometry, top: top)
        let bookID = reader.bookID
        pullOpening = Task { await reader.app.openForReader(bookID: bookID) }
    }

    /// The finger let the pull go: the panel goes to where it settles, back into the
    /// capsule or to a height, where the sheet then takes its place.
    private func pullLetGo(velocity: CGFloat) {
        guard let (target, top) = pull.release(velocity: velocity) else { return }
        settlePull(target, top: top)
    }

    /// The panel goes to `top` and, once there, the sheet takes its place (or, back in the
    /// capsule, the pull ends). A finger that let go where the panel is (the large sheet's
    /// top) moves nothing.
    private func settlePull(
        _ target: PlayerPull.Target, top: CGFloat, animation: Animation = PlayerPullLook.settle
    ) {
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            pull.top = top
            pull.drop = 0
        } completion: {
            guard pull.settling == target else { return }
            switch target {
            case .dismiss:
                pull.end()
            case .compact, .large:
                presentPulled(target)
            }
        }
    }

    /// The panel is at rest at a height: the sheet is presented there with no animation, and
    /// the panel goes once the sheet is on screen (`pullSheetShown`).
    private func presentPulled(_ target: PlayerPull.Target) {
        let opening = pullOpening
        Task {
            await opening?.value
            guard pull.settling == target else { return }
            // The playback error's alert came up meanwhile: no sheet can come over it.
            guard !isShowingPlayer, !isShowingSheet, reader.playbackError == nil else {
                pull.end()
                return
            }
            // The dimming is the reader's from the frame the panel goes (`pullSheetShown`):
            // where the sheet comes, at its height's share.
            playerSheetTop = pull.top
            playerTravel = target == .large ? 1 : 0
            playerReveal.isPending = true
            presentPlayer(target == .large ? .large : .compact, animated: false)
            pull.limitHandOff { recoverPull() }
        }
    }

    /// The sheet's first frame after a pull presented it, hidden (`PlayerSheetReveal`): a
    /// frame on, once the sheet has been laid out where it is, the panel under it goes and
    /// the sheet shows in the same update.
    private func pullSheetShown() {
        // Closing into the bar: the sheet stays hidden until it is gone.
        guard pull.settling != .dismiss else { return }
        guard pull.settling != nil else {
            playerReveal.show()
            return
        }
        guard pullEnding == nil else { return }
        let target = pull.settling
        pullEnding = Task {
            await DisplayFrame.next()
            // Not while the system still presents it, or moves it into place: its glass shown
            // mid-way could stay unseen until the sheet moved again (owner, seen once).
            await playerReveal.sheetSettled()
            guard pull.settling == target else {
                pullEnding = nil
                return
            }
            // The panel's update that takes it away shows the sheet (`PlayerPullPanel`); with
            // no panel in the reader to update, the sheet shows a frame on all the same.
            pull.end()
            await DisplayFrame.next()
            playerReveal.show()
            pullEnding = nil
        }
    }

    /// What decides whether the player closes into the bar, outside the reader's state.
    private var closeEnvironment: PlayerCloseEnvironment {
        PlayerCloseEnvironment(
            reduceMotion: reduceMotion, horizontalSizeClass: horizontalSizeClass,
            verticalSizeClass: verticalSizeClass, dynamicTypeSize: dynamicTypeSize,
            isVoiceOverOn: isVoiceOverOn)
    }

    /// The player closes (its close button, Open in Reader for this book, a swipe down that
    /// let it go drawn at `swiped`) back into the bar's capsule, the pull's way backward (the
    /// owner's request): the panel shows where the sheet is drawn, the sheet goes hidden in
    /// the same update and is dismissed unseen (a swipe's dismissal goes on as the system
    /// runs it), and the panel shrinks into the capsule, its icons fading in. Only where a
    /// pull could have opened it, with the bars showing; else (false) the sheet slides away.
    private func closePlayerIntoBar(swiped: CGRect? = nil) -> Bool {
        // A swipe's dismissal has been reported already (`playerDismissed`): the sheet is
        // still on screen, sliding away.
        guard canPullPlayer, !reduceMotion, hasShownControls, showsControls, isReading,
              swiped != nil || (isShowingPlayer && playerDetent != nil), playerReveal.canCollapse,
              !pull.isActive, let source = barCapsule, let geometry = pullGeometry(source),
              let start = swiped.map(geometry.swipeStart) ?? playerSheetTop.map({ (top: $0, drop: 0) })
        else { return false }
        let isSwipe = swiped != nil
        #if DEBUG
        Logger(subsystem: "com.chriszhong.HereBook", category: "Reader").debug(
            "Close into bar: top \(start.top, format: .fixed(precision: 1)), drop \(start.drop, format: .fixed(precision: 1)), swipe \(isSwipe)")
        #endif
        pull.collapse(geometry, from: start.top, drop: start.drop)
        pull.limitHandOff { recoverPull() }
        playerReveal.closeIntoPanel()
        // The bar is back under the panel at once, its capsule the panel's while it shows.
        playerDetent = nil
        Task {
            // The panel has been drawn where the sheet was, where its way starts.
            await DisplayFrame.next()
            guard pull.settling == .dismiss, pull.geometry == geometry else { return }
            if !isSwipe {
                playerReveal.afterTransition {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { isShowingPlayer = false }
                }
            }
            // A swipe's speed carries on as a release's does; a tap's way starts at rest.
            settlePull(.dismiss, top: geometry.top(for: .dismiss), animation: isSwipe ? PlayerPullLook.settle : PlayerPullLook.expand)
        }
        return true
    }

    /// The sheet reported where it is: the text keeps clear of it, and the dimming follows
    /// it. A report after the dismissal finished (the sheet's own size at the origin, once it
    /// left the window) is not a sheet over the text, nor one while the panel holds its place.
    private func sheetFrameReported(_ frame: CGRect?) {
        guard playerDetent != nil else { return }
        reader.setPlayerSheet(frame)
        playerSheetTop = frame?.minY
        pullSheetShown()
        let top = PlayerOverReader.sheetTop(of: frame, screenHeight: screenHeight)
        if top != playerSheet.top { playerSheet.top = top }
    }

    /// A finger began moving the open sheet (from `rest` to `frame`, window points): the
    /// panel takes its place under the finger, as a pull out of the bar would be there, and
    /// follows it (the owner's request: a drag of the open sheet plays the pull's way, back
    /// into the capsule or to a height). Where the player could close into the bar; else
    /// (false) the system drags the sheet. At large a drag up only stretches the sheet.
    private func sheetDragBegan(_ frame: CGRect, rest: CGRect) -> Bool {
        guard canPullPlayer, !reduceMotion, hasShownControls, showsControls, isReading, isShowingPlayer,
              let detent = playerDetent, !(detent == .large && frame.minY < rest.minY),
              !pull.isActive, let source = barCapsule, let geometry = pullGeometry(source)
        else { return false }
        pull.begin(geometry, top: frame.minY)
        sheetDrag.start = pull.top ?? frame.minY
        sheetDrag.follows = true
        playerReveal.followIntoPanel()
        // The bar is back under the panel, its capsule the panel's while it shows.
        playerDetent = nil
        return true
    }

    /// The finger let the sheet's panel go: back into the capsule, the sheet dismissed
    /// unseen, as a close; or to a height, where the hidden sheet goes too and shows again
    /// once the panel and it are there.
    private func sheetDragEnded(velocity: CGFloat, cancelled: Bool) {
        guard let (target, top) = pull.release(velocity: velocity, closes: !cancelled),
              let geometry = pull.geometry
        else { return }
        pull.limitHandOff { recoverPull() }
        switch target {
        case .dismiss:
            sheetDrag.follows = false
            playerReveal.closeIntoPanel()
            playerReveal.afterTransition {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { isShowingPlayer = false }
            }
            settlePull(.dismiss, top: top)
        case .compact, .large:
            let detent: PlayerDetent = target == .large ? .large : .compact
            playerReveal.setDetent?(detent)
            withAnimation(PlayerPullLook.settle, completionCriteria: .logicallyComplete) {
                pull.top = top
            } completion: {
                guard pull.settling == target, pull.geometry == geometry else { return }
                Task {
                    await playerReveal.sheetSettled()
                    guard pull.settling == target, isShowingPlayer else { return }
                    // The sheet is the reader's again while the panel still covers it, as a
                    // pull's presented sheet is (the bar goes at once under the panel); its
                    // last report hands the panel over a frame on (`pullSheetShown`).
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        playerDetent = detent
                        playerTravel = target == .large ? 1 : 0
                    }
                    sheetDrag.follows = false
                    sheetFrameReported(sheetDrag.lastFrame)
                    // What came while the finger held the panel comes once the sheet shows.
                    await DisplayFrame.next()
                    await DisplayFrame.next()
                    presentWaiting()
                }
            }
        }
    }

    /// A hand-off that never finished (`PlayerPull.limitHandOff`): the panel goes, and a sheet
    /// still presented is the reader's again, shown where it is; one that never came won't
    /// come hidden later.
    private func recoverPull() {
        pullEnding?.cancel()
        pullEnding = nil
        sheetDrag.follows = false
        playerReveal.isPending = false
        let closes = pull.settling == .dismiss
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if isShowingPlayer, !closes, playerDetent == nil {
                let detent = sheetDrag.detent ?? .compact
                playerDetent = detent
                playerTravel = detent == .large ? 1 : 0
            }
            pull.end()
        }
        guard isShowingPlayer, !closes else { return }
        playerReveal.show()
        sheetFrameReported(sheetDrag.lastFrame)
    }

    /// The player's dismissal has finished: the text has its whole band again, and what a
    /// reader action asked for meanwhile comes now.
    private func playerDismissed() {
        // A drag's panel that was not closing has no sheet to hand over to.
        if sheetDrag.follows, pull.isActive, pull.settling != .dismiss {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { pull.end() }
        }
        sheetDrag.follows = false
        reader.setPlayerSheet(nil)
        playerDetent = nil
        playerSheet.top = nil
        playerSheetTop = nil
        playerTravel = 0
        playerReveal.sheetGone()
        let action = afterPlayer
        afterPlayer = nil
        if let action { perform(action) }
    }

    /// What the reader presents (or does) from its own controls while the player may be up.
    enum AfterPlayer: Equatable {
        case contents, appearance, close
    }

    /// One sheet at a time (HIG; addendum A5): with the player up, it closes first and the
    /// action comes once its dismissal has finished.
    private func present(_ action: AfterPlayer) {
        // Under a finger the sheet can't go: the action waits for the drag's end.
        if isSheetUnderDrag {
            afterPlayer = action
            return
        }
        switch PlayerOverReader.route(isPlayerPresented: playerDetent != nil, isPlayerShowing: isShowingPlayer) {
        case .presentNow:
            perform(action)
        case .closePlayerFirst:
            afterPlayer = action
            isShowingPlayer = false
        case .afterPlayer:
            afterPlayer = action
        }
    }

    private func perform(_ action: AfterPlayer) {
        switch action {
        case .contents: contentsPosition = reader.currentPosition
        case .appearance: isShowingAppearance = true
        case .close: reader.close()
        }
    }

    /// Something the reader's state presents (Look Up, the playback error) is waiting: the
    /// player goes first.
    private func closePlayerForPresentation() {
        // Under a finger the sheet can't go: it does once the drag has ended (`presentWaiting`).
        guard !isSheetUnderDrag else { return }
        if PlayerOverReader.route(isPlayerPresented: playerDetent != nil, isPlayerShowing: isShowingPlayer)
            == .closePlayerFirst {
            isShowingPlayer = false
        }
    }

    /// What waited for a drag's end, the sheet at a height again: Look Up or the playback
    /// error close the player, and a reader action closes it first.
    private func presentWaiting() {
        guard playerDetent != nil, isShowingPlayer else { return }
        if reader.playbackError != nil || reader.lookUpTerm != nil { closePlayerForPresentation() }
        if let action = afterPlayer {
            afterPlayer = nil
            present(action)
        }
    }

    /// The panel holds the presented sheet's place under a finger, or settles it at a height
    /// (`sheetDragBegan`): the player is up, though the reader's detent is not set.
    private var isSheetUnderDrag: Bool {
        sheetDrag.follows && isShowingPlayer && pull.isActive
    }

    /// The reader is usable under the player at its compact height (addendum A5).
    private var isUsableUnderPlayer: Bool {
        PlayerOverReader.isReaderUsable(under: playerDetent)
    }

    // MARK: - State

    private var isReading: Bool { reader.phase == .reading }

    /// 回到朗读位置 (requests-5 decision 41, requests-6 decision 47), playing or paused, while
    /// no part of the listening sentence is on screen and a tap would move the text, and only
    /// for the page: not while a sheet covers it, where it could not be used and its color
    /// shows through the sheet's glass like a selected row. The compact player leaves the page
    /// usable: the button then floats just above the sheet (addendum A5).
    private var showsReturnButton: Bool {
        ReturnToListening.isShown(
            listening: reader.listening, isOnScreen: reader.listeningOnScreen, revealMoves: reader.returnMovesText,
            isShowingSheet: isCoveringSheetUp)
    }

    private var isShowingSheet: Bool {
        contentsPosition != nil || isShowingAppearance || playerDetent != nil || isShowingPlayFirst
            || reader.lookUpTerm != nil
    }

    /// A sheet covers the page: any but the player at its compact height, under which the
    /// reader stays usable (addendum A5).
    private var isCoveringSheetUp: Bool {
        contentsPosition != nil || isShowingAppearance || (playerDetent != nil && !isUsableUnderPlayer)
            || isShowingPlayFirst || reader.lookUpTerm != nil
    }

    private var chrome: ReaderChrome {
        let barInset = showsControls ? bottomBarTop.map { max(screenHeight - $0, 0) } ?? 0 : 0
        return ReaderChrome(
            barsShown: showsControls, barsPinned: isVoiceOverOn, returnButtonShown: showsReturnButton,
            pinnedBottomInset: isVoiceOverOn ? barInset : 0, bottomBarInset: barInset, sheetShown: isCoveringSheetUp)
    }

    /// What the chapters' text is set from: a change sets them again.
    private var textStyle: ReaderTextStyle {
        let app = reader.app
        let font = ReaderTextStyle.FontUse(
            reader.appearance.font, imported: app.importedFonts, isUsable: { app.fontDownloads.isUsable($0) })
        return ReaderTextStyle(
            appearance: reader.appearance, palette: theme.palette, language: reader.book?.metadata.language,
            displayScale: displayScale, longerSide: longerSide, font: font, boldText: legibilityWeight == .bold,
            increasedContrast: colorSchemeContrast == .increased)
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
        ListeningMark.shown(in: reader.app.playing, bookID: reader.bookID, stored: reader.storedListening)
    }

    private var isShowingContents: Binding<Bool> {
        Binding(get: { contentsPosition != nil }, set: { if !$0 { contentsPosition = nil } })
    }

    /// The playback error's alert, once no player is up (one presentation at a time).
    private var isShowingPlaybackError: Binding<Bool> {
        let isPlayerUp = playerDetent != nil || isSheetUnderDrag
        return Binding(
            get: { reader.playbackError != nil && !isPlayerUp }, set: { if !$0 { reader.playbackError = nil } })
    }

    /// Look Up's term, once no player is up (one sheet at a time).
    private var lookUpTerm: Binding<LookUpTerm?> {
        let isPlayerUp = playerDetent != nil || isSheetUnderDrag
        return Binding(get: { isPlayerUp ? nil : reader.lookUpTerm }, set: { reader.lookUpTerm = $0 })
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

/// 回到朗读位置's line: just above the compact player's sheet while it is up (addendum A5),
/// else the footer band's (`footerBottom`, from the screen's bottom edge). It reads the
/// sheet's top itself, so a frame report per frame while the sheet moves draws this line
/// again, not the reader's page.
private struct ReturnButtonLine<Content: View>: View {
    let sheet: PlayerSheetPlacement
    let isAbovePlayer: Bool
    let screenHeight: CGFloat
    let footerBottom: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(
                .bottom,
                PlayerOverReader.returnButtonBottom(
                    sheetTop: isAbovePlayer ? sheet.top : nil, screenHeight: screenHeight, footerBottom: footerBottom))
    }
}

/// A drag of the player sheet the pull's panel follows: where the panel's top was as it took
/// the sheet's place, and the sheet's last reported frame (its reports are not the reader's
/// while the panel holds its place). Not observed.
private final class PlayerSheetDrag {
    var start: CGFloat = 0
    /// The sheet's height as it last reported it, whether or not the reader follows it now.
    var detent: PlayerDetent?
    /// From the panel's takeover until the sheet is the reader's again or goes.
    var follows = false
    var lastFrame: CGRect?
}
