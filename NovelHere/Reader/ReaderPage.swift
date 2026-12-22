import CoreModel
import ListeningContracts
import ListeningCoordinator
import ReaderLayout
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
    @AppStorage("readerSecondsPerPage") private var secondsPerPage = 30.0

    private var autoInterval: Double? {
        guard reader.autoTurning, reader.canStartAutoTurn, scenePhase == .active,
            !isCoveringSheetUp, !reader.isBarHeld else { return nil }
        return min(120, max(2, secondsPerPage))
    }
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
    /// The longer side of the screen the reader is on, in pixels; 0 until the first layout.
    /// The screen's, not the window's: an iPad window being resized sets no text again.
    @State private var screenPixels: CGFloat = 0
    /// The screen's height and the bottom of its safe area (the home indicator's band),
    /// where the bottom bar and 回到朗读位置 go.
    @State private var screenHeight: CGFloat = 0
    @State private var bottomSafeArea: CGFloat = 0
    /// The screen's width inside its side safe areas.
    @State private var usableWidth: CGFloat = 0
    @AppStorage("readerTutorialStep") private var personalTutorial = ReaderTutorialStep.first
    @State private var practiceTutorial = ReaderTutorialStep.first

    private var tutorial: ReaderTutorialStep {
        get { reader.isPracticeBook ? practiceTutorial : personalTutorial }
        nonmutating set {
            if reader.isPracticeBook { practiceTutorial = newValue }
            else { personalTutorial = newValue }
        }
    }

    @State private var titleFrame = CGRect.zero
    @State private var playbackFrame = CGRect.zero
    /// The chapter title's width on one line, untruncated.
    @State private var titleWidth: CGFloat = 0
    /// Where the top bar's side buttons are, for the room between them.
    @State private var titleRoom = TopBarTitleRoom()
    /// The bottom bar's top edge on screen, for the text kept clear of it with VoiceOver on.
    @State private var bottomBarTop: CGFloat?
    /// The bottom bar's width, 0 until it is laid out.
    @State private var bottomBarWidth: CGFloat = 0
    /// Where the reader was when the contents opened (its current entry).
    @State private var contentsPosition: TextPosition?
    /// The contents' segment it opens at: the search for ⌘F.
    @State private var contentsSegment = ReaderContentsSheet.Segment.contents
    /// What the sheet's replacements page opens over itself (`-NHOpenContents`); nil when the
    /// sheet is opened by hand.
    @State private var contentsReplacementsOpening: ReplacementList.Opening?
    @State private var isShowingAppearance = false
    /// The full player, presented here: the root's sheet cannot come up over this cover.
    @State private var isShowingPlayer = false
    /// The headphones' tap is opening the book for listening before the panel comes out of
    /// the capsule (`showPlayer`): another tap meanwhile does nothing (a pull meanwhile, or a
    /// scrub still held as the book opens, supersedes the tap).
    @State private var isOpeningForPlayer = false
    /// The bottom bar's swipe up (decision 82): the panel it pulls and its hand-offs to the
    /// sheet and back (`PlayerSheetHandOff`).
    @State private var handOff = PlayerSheetHandOff()
    private var pull: PlayerPull { handOff.pull }
    private var playerReveal: PlayerSheetReveal { handOff.reveal }
    /// The bar's capsule as it stands: what the player closes back into (nil with VoiceOver).
    @State private var barCapsule: PlayerPullSource?
    /// The height the full player opens at: compact over the text (requests-10 decision 65).
    @State private var playerOpening = PlayerDetent.compact
    /// The player's height while it is up, from its opening until its dismissal has
    /// finished; nil otherwise. At compact the reader stays usable under it (addendum A5).
    @State private var playerDetent: PlayerDetent?
    /// Where the player sheet is: read only by 回到朗读位置's line and the dimming drawn here
    /// (`ReaderPlayerDimming`), so the sheet's moves do not draw the page again.
    @State private var playerSheet = PlayerSheetPlacement()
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
    /// makes them, and they fade in two frames later with the status bar.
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
                    // seen, before the keyboard's region was ignored below) changes no
                    // picture's size and lays nothing out again.
                    .onGeometryChange(for: ScreenMetrics.self) { proxy in
                        let insets = proxy.safeAreaInsets
                        return ScreenMetrics(
                            width: proxy.size.width + insets.leading + insets.trailing,
                            height: proxy.size.height + insets.top + insets.bottom, bottomSafeArea: insets.bottom,
                            usableWidth: proxy.size.width,
                            usable: TopBarTitleRoom.Span(proxy.frame(in: .global)))
                    } action: { metrics in
                        screenPixels = Self.currentScreenPixels ?? max(metrics.width, metrics.height) * displayScale
                        screenHeight = metrics.height
                        usableWidth = metrics.usableWidth
                        bottomSafeArea = metrics.bottomSafeArea
                        titleRoom.screenWidth = metrics.width
                        titleRoom.usable = metrics.usable
                    }
                status
            }
            // A hardware keyboard's shortcuts, off while anything covers the page (the arrows stay
            // on under the compact player, which leaves the page usable).
            .background {
                ReaderKeyboardShortcuts(
                    reader: reader, isReading: isReading,
                    isCovered: isShowingSheet || reader.playbackError != nil,
                    arrowsCovered: isCoveringSheetUp || reader.playbackError != nil,
                    search: { present(.search) }, close: { present(.close) })
            }
            .overlay(alignment: .bottom) { bottomControls }
            // The reader has no text field: a keyboard (the Contents sheet's search) moves
            // neither the bottom bar nor the band the text is read in.
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if hasShownControls { controls }
            }
            .toolbarVisibility(showsControls ? .visible : .hidden, for: .navigationBar)
            // The top bar floats: no background or blur behind its buttons and title.
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        }
        // VoiceOver's escape (a two-finger scrub) closes the reader as Close does: a
        // full-screen cover gets none from the system.
        .accessibilityAction(.escape) { present(.close) }
        // Under the player above compact the reader is covered, as under a modal sheet.
        .accessibilityHidden(playerSheet.coversReader)
        // The cover reads in the page's light or dark: the status bar (which an environment
        // value never reached), the bars, and the sheets presented from here.
        .preferredColorScheme(palette.isDark ? .dark : .light)
        // The reader dims itself under the player above compact (`ReaderPlayerDimming`): the
        // system's dimming came out green over this cover.
        .overlay {
            ReaderPlayerDimming(
                sheet: playerSheet, pull: pull, isPlayerUp: playerDetent != nil, isDrawn: canPullPlayer,
                screen: CGSize(width: usableWidth, height: screenHeight), dynamicTypeSize: dynamicTypeSize,
                bottomInset: bottomSafeArea)
        }
        // The bar's pull (decision 82): its panel, with the player laid out ahead of time,
        // outside the navigation stack, as the player has one of its own.
        .overlay {
            if hasShownControls, canPullPlayer, isReading, usableWidth > 0, screenHeight > 0 {
                PlayerPullPanel(pull: pull, screen: CGSize(width: usableWidth, height: screenHeight), reveal: playerReveal)
            }
        }
        .overlay {
            let visible = tutorialActive && showsControls && !isShowingSheet
                && !pull.isActive && !reader.isScrubbing && reader.playbackError == nil
            ReaderTutorial(step: tutorial, target: visible ? (tutorial == .contents ? titleFrame : playbackFrame) : nil) {
                tutorial = $0
            }
        }
        .onChange(of: isShowingPlayer) { _, showing in
            if showing && tutorialActive && tutorial == .player { tutorial = tutorial.next }
        }
        // The status bar comes and goes with the bars, in every page turn (the owner's call);
        // with the bars hidden, scrolling text runs under its place.
        .statusBarHidden(!showsControls)
        .persistentSystemOverlays(showsControls ? .automatic : .hidden)
        .onChange(of: textStyle, initial: true) { _, style in
            // The screen's size is known after the first layout.
            guard screenPixels > 0 else { return }
            reader.setStyle(style)
        }
        .onChange(of: theme, initial: true) { _, theme in
            reader.setTheme(theme)
        }
        .onChange(of: reader.canStartAutoTurn) { _, allowed in
            if !allowed { reader.autoTurning = false }
        }
        .onChange(of: reader.appearance.keepsScreenOn || reader.autoTurning, initial: true) { _, keepsOn in
            UIApplication.shared.isIdleTimerDisabled = keepsOn
        }
        .onChange(of: wantsControls, initial: true) { _, wants in
            if wants { hasShownControls = true }
        }
        .onChange(of: pull.isDragging) { _, isDragging in
            reader.isPullingPlayer = isDragging
        }
        // A swipe down that lets the player go closes it into the bar, as its close button
        // does (a closure made with what decides it as it is now).
        .onChange(of: closeEnvironment, initial: true) {
            playerReveal.onSwipedAway = { frame in closePlayerIntoBar(swiped: frame) }
            playerReveal.onDragBegan = { frame, rest in sheetDragBegan(frame, rest: rest) }
            handOff.host = PlayerSheetHandOff.Host(
                // The playback error's alert, or another sheet, came up meanwhile: no sheet can
                // come over it.
                canPresent: { !isShowingPlayer && !isShowingSheet && reader.playbackError == nil },
                present: { detent in
                    // The dimming is the reader's from the frame the panel goes: where the
                    // sheet comes, at its height's share.
                    playerSheet.drawnTop = pull.top
                    playerSheet.travel = detent == .large ? 1 : 0
                    presentPlayer(detent, animated: false)
                },
                // Not under a finger on the bar (a scrub): it has the bar now.
                presentSliding: { detent in if !reader.isBarHeld { presentPlayer(detent) } },
                isPresented: { isShowingPlayer },
                dismiss: { isShowingPlayer = false },
                // The bar is back under the panel at once, its capsule the panel's while it shows.
                covered: { playerDetent = nil },
                uncovered: { detent in sheetUncovered(detent) })
        }
        // The bars show from a later update than the one that made them, in an animation
        // as a tap's (`surfaceTapped`): the status bar comes only so.
        .task(id: hasShownControls) {
            guard hasShownControls, !areBarsMade else { return }
            await DisplayFrame.next()
            await DisplayFrame.next()
            withAnimation(.readerBars) { areBarsMade = true }
        }
        // The bars are made a second after the text first shows, while they are hidden, so
        // that the first tap shows them at once.
        .task(id: isReading) {
            guard isReading, !hasShownControls else { return }
            try? await Task.sleep(for: .seconds(1))
            hasShownControls = true
        }
        #if DEBUG
        // -NHOpenReaderPlayer: the player opens as the headphones open it, once per launch.
        .task(id: isReading) {
            guard isReading, let opening = DebugLaunch.readerPlayerOpening(.standard) else { return }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, isReading, !isShowingSheet else { return }
            if !reader.isChromeVisible { reader.surfaceTapped() }
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, !isShowingSheet else { return }
            openPlayer(opening)
        }
        // -NHOpenContents: the contents sheet opens on a segment, once per launch.
        .task(id: isReading) {
            guard isReading, let opening = DebugLaunch.contentsOpening(.standard) else { return }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, isReading, !isShowingSheet else { return }
            contentsSegment = opening.segment
            contentsReplacementsOpening = opening.replacements
            contentsPosition = reader.currentStoredPosition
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
            if let stop, stop.bookID == reader.bookID { reader.listeningStopped(stop) }
        }
        // Sleep Timer on the Home Screen icon's menu (decision 78): the player, where the
        // timer counts down, unless another sheet is up (one sheet at a time).
        .onChange(of: reader.app.readerPlayerRequest) {
            if !isShowingSheet, reader.playbackError == nil { presentPlayer(nil) }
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
            // Only when no reader follows: another book's reader sets it itself, and this
            // callback may run after that one's.
            if reader.app.reader == nil { UIApplication.shared.isIdleTimerDisabled = false }
            // The reveal outlives the page in the sheet's coordinator: let go of the page.
            playerReveal.onSwipedAway = nil
            playerReveal.onDragBegan = nil
            playerReveal.setDetent = nil
            handOff.host = PlayerSheetHandOff.Host()
        }
        .sheet(isPresented: isShowingContents) {
            if let book = reader.book, let contentsPosition {
                ReaderContentsSheet(
                    reader: reader, book: book, current: contentsPosition, segment: contentsSegment,
                    replacementsOpening: contentsReplacementsOpening)
                    .withAppEnvironment(reader.app)
            }
        }
        .sheet(isPresented: $isShowingAppearance) {
            let language = reader.surface?.shownChapter(reader.chapterIndex)?.text.language
                ?? reader.book?.metadata.language
            ReaderAppearanceSheet(reader: reader, secondsPerPage: $secondsPerPage, bookLanguage: language, barWidth: bottomBarWidth)
                .withAppEnvironment(reader.app)
        }
        // The player reports the frame it covers, so the text the voice reads stays above it,
        // and its height: at compact it is nonmodal and the reader stays usable (addendum A5).
        .sheet(isPresented: $isShowingPlayer, onDismiss: playerDismissed) {
            FullPlayerView(
                opening: playerOpening, screenHeight: screenHeight, isNonmodalAtCompact: true,
                // Where the reader draws its dimming (`ReaderPlayerDimming`, an iPhone in
                // portrait); elsewhere, an iPad window at compact width too, the system's.
                drawsOwnDimming: canPullPlayer,
                onSheetFrame: { frame in
                    handOff.sheetFrame(frame)
                    sheetFrameReported(frame)
                },
                onDetentChange: { detent in
                    handOff.lastDetent = detent
                    if playerDetent != nil { playerDetent = detent }
                },
                onTravelChange: { travel in
                    if playerDetent != nil { playerSheet.travel = travel }
                },
                reveal: playerReveal,
                onClose: { bookID in
                    // Open in Reader for this book: the reader is here already.
                    guard bookID == nil || bookID == reader.bookID else { return false }
                    return closePlayerIntoBar()
                })
                .withAppEnvironment(reader.app)
        }
        .sheet(isPresented: $isShowingPlayFirst) {
            PlayFirstSheet()
                .withAppEnvironment(reader.app)
        }
        // The Play First notice's feed: the snapshot's notice, and whether VoiceOver or
        // Switch Control keeps it up until dismissed.
        .playbackNoticeUpdates()
        .sheet(item: lookUpTerm) { term in
            // The dictionary closes itself with its own button, past SwiftUI's binding:
            // the term is cleared here, or the sheet would come back after the next one.
            LookUpView(term: term)
                .onDisappear { if reader.lookUpTerm?.id == term.id { reader.lookUpTerm = nil } }
                .withAppEnvironment(reader.app)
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
            ScrollReaderView(
                reader: reader, infinite: turn == .infiniteScroll, autoTurning: reader.autoTurning,
                autoInterval: autoInterval)
        } else {
            PagedReaderView(reader: reader, turn: turn == .curl && reduceMotion ? .slide : turn)
                .task(id: autoInterval) {
                    guard let interval = autoInterval else { return }
                    await reader.turnPages(every: interval)
                }
        }
    }

    @ViewBuilder
    private var status: some View {
        switch reader.phase {
        case .opening:
            VStack(spacing: 12) {
                DelayedProgressView()
                if reader.isApplyingReplacements {
                    Text("Applying replacements…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        case .failed(let message):
            ContentUnavailableView("Couldn't Open the Book", systemImage: "exclamationmark.triangle", description: Text(message))
                .background(.background)
        case .reading:
            let words = reader.isApplyingReplacements
                ? String(localized: "Applying replacements…") : reader.playWaitWord
            ZStack(alignment: .top) {
                if let words {
                    waitNotice(words)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .animation(.easeInOut(duration: 0.2), value: words)
        }
    }

    /// Over the text while a chapter asked for waits for the book's replacements (decision
    /// 121: a rule has no time limit, so the text of before, or none, may stay a while):
    /// small, at the top, and it takes no touch. Also while a play waits for its chapter
    /// as listening has it (`ReaderModel.playWaitWord`).
    private func waitNotice(_ words: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(verbatim: words)
                .font(.footnote)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassOrMaterial(in: .capsule)
        .padding(.top, 8)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }

    /// The book cannot open yet because its first chapter waits for the book's replacements
    /// (decision 121). A rule that never ends would keep it so: the bars show, with Close
    /// and the contents, where the rule is turned off or changed.
    private var isHeldOpening: Bool {
        ReaderControls.areOfferedWhileOpening(phase: reader.phase, isApplyingReplacements: reader.isApplyingReplacements)
    }

    /// 回到朗读位置 over the bottom bar. The bar is made the first time the controls show
    /// and then kept, faded out, untouchable and hidden from VoiceOver while they are
    /// hidden (design.md §1.2's keep-alive fallback: making it at each show cost more than a
    /// 120 Hz frame, measured), and likewise while the player is up at any height (at compact
    /// its glass would show through the sheet's, and VoiceOver would reach its buttons under
    /// it; a pull's large sheet comes over it), in place, so the band the text follows in does
    /// not change. It stands as far from the
    /// screen's bottom as from its sides, into the home indicator's band; with the bars
    /// hidden the button sits in the page's footer band.
    private var bottomControls: some View {
        ZStack(alignment: .bottom) {
            if hasShownControls {
                let showsBar = showsControls && playerDetent == nil
                ReaderBottomBar(
                    reader: reader, pull: pull, canPullPlayer: canPullPlayer, hidesCapsule: hidesCapsuleUnderSheet,
                    practicingSwipe: tutorialActive && (tutorial == .navigate || tutorial == .player)
                ) { source in
                    // One rule for both presenters (`PlayerSheetHandOff.playerAsked`; the capsule
                    // takes no touch while a pull shows).
                    handOff.playerAsked { showPlayer(from: source) }
                } pullsPlayer: { source, top in
                    pullBegan(source, top: top)
                } letsPullGo: { velocity in
                    pullLetGo(velocity: velocity)
                } capsuleChanged: { source in
                    barCapsule = source
                } capsuleMeasured: { frame in
                    playbackFrame = frame
                } didNavigate: {
                    if tutorialActive && tutorial == .navigate { tutorial = tutorial.next }
                }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                        bottomBarTop = frame.minY
                        bottomBarWidth = frame.width
                    }
                    .padding(.bottom, barBottomPadding)
                    .opacity(showsBar ? 1 : 0)
                    // A swipe up keeps its touch to the lift even if the bars hide meanwhile.
                    .allowsHitTesting(showsBar || pull.isDragging)
                    .accessibilityHidden(!showsBar)
                    // At once when a pull's sheet takes the panel's place over it.
                    .animation(pull.isActive ? nil : .readerBars, value: playerDetent == nil)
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

    /// On an iPad the reader's sheets end about 20 points above the screen's bottom edge
    /// (Contents and Appearance, measured on the iPad Pro 13-inch with iOS 27), across the
    /// bar's capsule, which sits in the home indicator's band: the capsule showed blurred
    /// through the sheet's glass, and its lower edge below the sheet. It goes while any sheet
    /// is over the reader (Contents, Appearance, Look Up, Play First; the player hides the
    /// whole bar). An iPhone's sheets end a few points above the screen's bottom edge too
    /// (about 8 points, iPhone 18 Pro), but below the whole bar, which shows only blurred
    /// through their glass, like the page behind it, never cut by a sheet's edge: there the
    /// capsule stays as it was.
    private var hidesCapsuleUnderSheet: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && isShowingSheet
    }

    /// From the screen's bottom edge to the footer band's bottom (回到朗读位置's line): above
    /// the bottom bar while it shows, else the page's own footer band.
    private var footerBandBottom: CGFloat {
        showsControls
            ? barBottomPadding + ReaderBottomBar.circleSize + ReaderBottomBar.gapAbove
                + PlayerOverReader.returnButtonOverhang
            : max(bottomSafeArea, PageGeometry.minimumBottomPadding)
    }

    /// From the screen's bottom edge to the bottom bar's.
    private var barBottomPadding: CGFloat {
        ReaderBottomBar.bottomPadding(safeArea: bottomSafeArea)
    }

    /// Opaque, not glass: it sits on the page while reading. Centered on the page's footer
    /// band (`PageGeometry.footer`, whose title and number give way to it), between the
    /// text and the home indicator, so it covers no line; while the bars show, just above
    /// the bottom bar. Its type grows with Dynamic Type only as far as that band leaves
    /// room. It shows while a finger scrubs but takes no touch: the scrub holds the text.
    /// It fades as the page's footer does in its place (`PageViewController.setFooterHidden`).
    private var returnToListening: some View {
        ZStack {
            if showsReturnButton {
                returnButton
                    .transition(.opacity)
            }
        }
        // The same room with and without the button, which so fades where it stands.
        .frame(height: PageGeometry.footerHeight)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: showsReturnButton)
        // The fade's animation stays in here: where the line stands is the player sheet's to
        // say (`ReturnButtonLine`), with no lag behind it.
        .geometryGroup()
    }

    private var returnButton: some View {
        Button("Back to Listening Position", systemImage: "arrow.uturn.down") { reader.returnToListening() }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .accessibilityShowsLargeContentViewer()
            .fixedSize()
            // The capsule is drawn small, in the footer band; a tap 44 points tall
            // around it takes it all the same.
            .background {
                Color.clear
                    .frame(height: 44)
                    .contentShape(.rect)
                    .onTapGesture { reader.returnToListening() }
                    .accessibilityHidden(true)
            }
            .allowsHitTesting(!reader.isBarHeld)
    }

    /// The Play First notice (design-3 §8.9; decision 51, PLAN 6.11): opaque, for its few seconds (until
    /// dismissed under VoiceOver or Switch Control), in the footer band; 回到朗读位置 wins
    /// that place, and neither shows while a sheet is up. Not while a finger scrubs or pulls
    /// the player.
    @ViewBuilder
    private var playbackNotice: some View {
        if let notice = shownNotice {
            PlaybackNoticeBanner(
                notice: notice, onPlayFirst: { isShowingPlayFirst = true }, onDismiss: { PlaybackNotices.shared.dismiss() }
            )
            .allowsHitTesting(!reader.isBarHeld)
        }
    }

    /// The notice the reader shows now: none while 回到朗读位置 or a sheet is up.
    private var shownNotice: SourceNotice? {
        guard !showsReturnButton, !isShowingSheet else { return nil }
        return PlaybackNotices.shared.shown
    }

    /// The top bar. While a finger scrubs or pulls the player, none of its items takes a
    /// touch, so a second finger opens nothing.
    @ToolbarContentBuilder
    private var controls: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Close", systemImage: "xmark") { present(.close) }
                .floatingBarButton()
                .allowsHitTesting(!reader.isBarHeld)
                .onGeometryChange(for: TopBarTitleRoom.Span.self) { TopBarTitleRoom.Span($0.frame(in: .global)) } action: {
                    titleRoom.close = $0
                }
        }
        // The chapter's title in a glass capsule (as Photos shows its date): with no bar
        // background, a bare title would sit on the text. The bar's own shared background
        // does not draw behind a principal item (seen on iOS 27), so the capsule is the
        // title's own, as tall as the bar's buttons. Its type is Photos' (subheadline,
        // semibold) and tightens before it truncates. There is no fixed width: it is as wide
        // as its title, up to the room the side buttons leave. The bar alone gave it that room
        // in portrait but only about 180 points in landscape (seen on iOS 27), so it asks for
        // its title's width, capped at the room between the side groups as they stand
        // (`TopBarTitleRoom`), and for no width until that is known. Tapping it opens the
        // contents at the current chapter (there is no separate Contents button), so it is
        // always there: an untitled chapter (front matter) shows the book's title, and a book
        // with no title either shows "Contents". A control, not a heading: VoiceOver reads
        // "Contents", the title, "button".
        ToolbarItem(placement: .principal) {
            Button {
                present(.contents)
                if tutorialActive, tutorial == .contents, contentsPosition != nil { tutorial = tutorial.next }
            } label: {
                Text(capsuleTitle)
                    .font(Self.titleFont)
                    .lineLimit(1)
                    .allowsTightening(true)
                    .minimumScaleFactor(0.85)
                    .frame(minWidth: minimumTitleWidth)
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
            .glassOrMaterial(in: .capsule, interactive: true)
            .disabled(!isReading && !isHeldOpening)
            .allowsHitTesting(!reader.isBarHeld)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { titleFrame = $0 }
            .accessibilityLabel(Text("Contents"))
            .accessibilityValue(Text(capsuleTitle))
            .accessibilityHint(Text("Shows the contents"))
            .accessibilityInputLabels([Text("Contents"), Text(capsuleTitle)])
        }
        .sharedBackgroundHidden()
        ToolbarItemGroup(placement: .topBarTrailing) {
            bookmarkButton
                .floatingBarButton()
                .allowsHitTesting(!reader.isBarHeld)
                .onGeometryChange(for: TopBarTitleRoom.Span.self) { TopBarTitleRoom.Span($0.frame(in: .global)) } action: {
                    titleRoom.bookmark = $0
                }
            Button("Appearance", systemImage: "textformat.size") { present(.appearance) }
                .floatingBarButton()
                .allowsHitTesting(!reader.isBarHeld)
                .onGeometryChange(for: TopBarTitleRoom.Span.self) { TopBarTitleRoom.Span($0.frame(in: .global)) } action: {
                    titleRoom.appearance = $0
                }
        }
    }

    static let titleFont = Font.subheadline.weight(.semibold)

    /// The least width the title asks for: its own, up to the room between the side buttons
    /// less the capsule's padding; none until that room is known.
    private var minimumTitleWidth: CGFloat? {
        titleRoom.width.map { min(titleWidth, max($0 - 2 * Self.titlePadding, 0)) }
    }

    /// The title capsule's padding on each side.
    private static let titlePadding: CGFloat = 12

    /// The top bar's title: the chapter's, else the book's (front matter has no chapter
    /// title), else "Contents".
    private var capsuleTitle: String {
        if !reader.chapterTitle.isEmpty { return reader.chapterTitle }
        if let title = reader.book?.metadata.title, !title.isEmpty { return title }
        return String(localized: "Contents")
    }

    /// One button in both states, so its symbol changes in place and VoiceOver stays on it.
    private var bookmarkButton: some View {
        let isBookmarked = reader.isBookmarkedHere
        return Button {
            Task { await reader.toggleBookmarkHere() }
        } label: {
            Label(
                isBookmarked ? LocalizedStringKey("Remove Bookmark") : LocalizedStringKey("Add Bookmark"),
                systemImage: isBookmarked ? "bookmark.fill" : "bookmark")
                .contentTransition(.symbolEffect(.replace))
        }
        .disabled(!isBookmarked && !isReading)
    }

    // MARK: - The player

    /// The headphones (requests-10 decision 65): the reader's book is opened for listening
    /// when no book with a listening position is (`openForReader`, decision 68), then the
    /// full player, compact over the text, and the listening sentence brought above it once
    /// the sheet settles when the reader wants that (`playerWillOpen`). At regular width it
    /// opens large (an iPhone in landscape, which shows it full height anyway; an iPad before
    /// iPadOS 26, a card in the middle of the screen at its one height, `SheetPlacement`),
    /// except where it is a card rising from the bottom edge (an iPad from iPadOS 26), compact
    /// there as on an iPhone.
    private func openPlayer(_ opening: PlayerDetent? = nil) {
        Task {
            await reader.app.openForReader(bookID: reader.bookID)
            // As `showPlayer`: the playback error's alert, another sheet, or a finger on the
            // bar came meanwhile, and no sheet comes over it.
            guard !isShowingSheet, reader.playbackError == nil, !reader.isBarHeld else { return }
            presentPlayer(opening)
        }
    }

    /// `animated` false: the sheet comes at once where a pull's panel came to rest
    /// (decision 82).
    private func presentPlayer(_ opening: PlayerDetent?, animated: Bool = true) {
        guard !isShowingPlayer else { return }
        let opening = opening ?? (horizontalSizeClass == .regular && !SheetPlacement.shared.isRisingCard ? .large : .compact)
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
    /// .isAvailable`: an iPhone in portrait, an iPad window at regular width from iPadOS 26).
    private var canPullPlayer: Bool {
        PlayerPullGeometry.isAvailable(horizontalSizeClass: horizontalSizeClass, verticalSizeClass: verticalSizeClass)
    }

    /// The headphones: the player comes out of the capsule as a pull's would, to compact
    /// (`PlayerSheetHandOff.expand`), where the panel can show; else (no panel here, Reduce
    /// Motion, VoiceOver's longer capsule) the sheet slides up as before. The book is opened
    /// for listening first, so the panel's player shows it from its first frame; the bar
    /// stays itself meanwhile, and the panel comes out of the capsule as it stands then (a
    /// tap may have hidden the bars, another sheet may have come). A pull since the tap, or a
    /// finger on the bar as the book opens (a scrub), wins: the tap then opens nothing.
    private func showPlayer(from source: PlayerPullSource?) {
        guard let source, canExpandFromBar, pullGeometry(source) != nil else {
            openPlayer()
            return
        }
        guard !isOpeningForPlayer else { return }
        isOpeningForPlayer = true
        let bookID = reader.bookID
        let pullAtTap = pull.token
        Task {
            await reader.app.openForReader(bookID: bookID)
            isOpeningForPlayer = false
            // The playback error's alert, or another sheet, came up meanwhile: no sheet can
            // come over it. A pull since the tap (even one gone back into the capsule) or a
            // finger on the bar now had the last word.
            guard !isShowingPlayer, !isShowingSheet, reader.playbackError == nil,
                  pull.isCurrent(pullAtTap), !pull.isActive, !reader.isBarHeld
            else { return }
            guard canExpandFromBar, showsControls, let source = barCapsule, let geometry = pullGeometry(source) else {
                presentPlayer(nil)
                return
            }
            handOff.expand(geometry, to: .compact)
        }
    }

    /// Whether the headphones may grow the panel out of the capsule now.
    private var canExpandFromBar: Bool {
        canPullPlayer && !reduceMotion && hasShownControls && isReading && !isShowingPlayer && !pull.isActive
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

    /// A swipe up began on the capsule: the panel comes out of it, laid out for the heights
    /// the sheet would have now, and the book is opened for listening meanwhile, as the
    /// headphones open it.
    private func pullBegan(_ source: PlayerPullSource, top: CGFloat) {
        guard !isShowingPlayer, !pull.isActive, let geometry = pullGeometry(source) else { return }
        let bookID = reader.bookID
        handOff.begin(geometry, top: top, opening: Task { await reader.app.openForReader(bookID: bookID) })
    }

    /// The finger let the pull go: the panel goes to where it settles, back into the
    /// capsule or to a height, where the sheet then takes its place.
    private func pullLetGo(velocity: CGFloat) {
        handOff.release(velocity: velocity)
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
              !pull.isActive, let source = barCapsule, let geometry = pullGeometry(source)
        else { return false }
        return handOff.close(geometry, swiped: swiped, sheetTop: playerSheet.drawnTop)
    }

    /// The sheet reported where it is: the text keeps clear of it, and the dimming follows
    /// it. A report after the dismissal finished (the sheet's own size at the origin, once it
    /// left the window) is not a sheet over the text, nor one while the panel holds its place.
    private func sheetFrameReported(_ frame: CGRect?) {
        guard playerDetent != nil else { return }
        reader.setPlayerSheet(frame)
        playerSheet.drawnTop = frame?.minY
        handOff.sheetShown()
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
        handOff.dragBegan(geometry, frame: frame)
        return true
    }

    /// The sheet is the reader's again at `detent` after the panel held its place (a drag let
    /// go at a height, a hand-off recovered): the bar goes, the dimming and the text follow
    /// the sheet as it last reported itself, and what came while the finger held the panel
    /// comes once the sheet shows.
    private func sheetUncovered(_ detent: PlayerDetent) {
        withoutAnimation {
            if playerDetent == nil {
                playerDetent = detent
                playerSheet.travel = detent == .large ? 1 : 0
            }
        }
        sheetFrameReported(handOff.lastFrame)
        Task {
            await DisplayFrame.next()
            await DisplayFrame.next()
            presentWaiting()
        }
    }

    /// The player's dismissal has finished: the text has its whole band again, and what a
    /// reader action asked for meanwhile comes now.
    private func playerDismissed() {
        handOff.sheetGone()
        reader.setPlayerSheet(nil)
        playerDetent = nil
        playerSheet.top = nil
        playerSheet.drawnTop = nil
        playerSheet.travel = 0
        let action = afterPlayer
        afterPlayer = nil
        if let action { perform(action) }
    }

    /// What the reader presents (or does) from its own controls while the player may be up.
    enum AfterPlayer: Equatable {
        /// `search`: the contents at the book's search (⌘F).
        case contents, search, appearance, close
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
        case .contents, .search:
            contentsSegment = action == .search ? .search : .contents
            contentsReplacementsOpening = nil
            contentsPosition = reader.currentStoredPosition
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
        handOff.followsDrag && isShowingPlayer && pull.isActive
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

    /// The longer side, in pixels, of the screen the app's window is on now.
    private static var currentScreenPixels: CGFloat? {
        (AppWindow.current?.windowScene?.screen.nativeBounds.size).map { max($0.width, $0.height) }
    }

    /// What the chapters' text is set from: a change sets them again.
    private var textStyle: ReaderTextStyle {
        let app = reader.app
        let font = ReaderTextStyle.FontUse(
            reader.appearance.font, imported: app.importedFonts, isUsable: { app.fontDownloads.isUsable($0) })
        return ReaderTextStyle(
            appearance: reader.appearance, palette: theme.palette, language: reader.book?.metadata.language,
            displayScale: displayScale, longerSide: screenPixels / displayScale, font: font, boldText: legibilityWeight == .bold,
            increasedContrast: colorSchemeContrast == .increased)
    }

    /// The theme being made in the appearance sheet, shown before it is named (design-2
    /// §4.4); else the appearance's theme, or the system's appearance's while none is picked
    /// (the system's as read outside the cover, which asks for the page's own; §9).
    private var theme: ReaderTheme {
        reader.app.themeInEffect(systemIsDark: systemColorScheme == .dark)
    }

    /// Not while the book opens (a moment), so that the cover comes up without them; when
    /// it fails they show, with the close button, and when it waits for the book's
    /// replacements (`isHeldOpening`). Only once they were made (`areBarsMade`).
    private var showsControls: Bool {
        wantsControls && areBarsMade
    }

    private var tutorialActive: Bool {
        tutorial != .finished && isReading && !isVoiceOverOn
            && reader.chapterSpan?.supportsTutorial(in: reader.chapterIndex) == true
    }

    private var wantsControls: Bool {
        if case .failed = reader.phase { return true }
        if isHeldOpening { return true }
        return reader.isChromeVisible || isVoiceOverOn || tutorialActive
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
    /// Where that width is in the window.
    var usable: TopBarTitleRoom.Span
}

/// The room the top bar's side buttons leave its title, from where they are on screen. Pure.
/// The side buttons keep to the bar's ends whatever the title's width, as long as it fits
/// between them, so a title no wider than this moves nothing it is worked out from.
nonisolated struct TopBarTitleRoom: Equatable, Sendable {
    /// From left to right in the window, in either layout direction.
    nonisolated struct Span: Equatable, Sendable {
        var minX: CGFloat
        var maxX: CGFloat

        init(minX: CGFloat, maxX: CGFloat) {
            self.minX = minX
            self.maxX = maxX
        }

        init(_ frame: CGRect) {
            self.init(minX: frame.minX, maxX: frame.maxX)
        }
    }

    var screenWidth: CGFloat = 0
    /// The width inside the side safe areas.
    var usable: Span?
    var close: Span?
    var bookmark: Span?
    var appearance: Span?

    /// Nil until every button's place is known, and while the places are not those of the
    /// screen as it is now (it has turned, or the window was resized, and the bar has not
    /// been laid out again).
    ///
    /// A button's frame may be smaller than the glass around it. The glass keeps inside the
    /// bar's margin, so it reaches past the frame by less than the frame stands from the
    /// edge; as much is left free on the side toward the title, which covers the glass there
    /// and a gap.
    var width: CGFloat? {
        guard let usable, let close, let bookmark, let appearance else { return nil }
        let group = Span(minX: min(bookmark.minX, appearance.minX), maxX: max(bookmark.maxX, appearance.maxX))
        let (left, right) = close.minX < group.minX ? (close, group) : (group, close)
        guard left.minX >= 0, left.minX < left.maxX, left.maxX < right.minX, right.minX < right.maxX,
              right.maxX <= screenWidth
        else { return nil }
        let start = left.maxX + max(left.minX - usable.minX, 0)
        let end = right.minX - max(usable.maxX - right.maxX, 0)
        return max(end - start, 0)
    }
}

/// The dimming the reader draws under the player sheet: the panel's at the same top
/// (`PlayerPullGeometry.dim`), so the two meet with no step: none at compact, `largeDim` at
/// large, and as the sheet leaves (its layout stays large as it slides away), with its top.
/// It reads the sheet's place itself (`PlayerSheetPlacement`), so a frame report per frame
/// while the sheet moves draws this, not the reader's page. It takes the reader's touches
/// where it dims, as the system's did; a tap on it does nothing, as on the system's at large.
/// Drawn only where the pull's panel is (`isDrawn`); the reader is covered for VoiceOver
/// under it wherever the sheet is above compact (`coversReader`).
private struct ReaderPlayerDimming: View {
    let sheet: PlayerSheetPlacement
    let pull: PlayerPull
    let isPlayerUp: Bool
    let isDrawn: Bool
    let screen: CGSize
    let dynamicTypeSize: DynamicTypeSize
    let bottomInset: CGFloat

    var body: some View {
        let dim = self.dim
        ZStack {
            if isDrawn {
                Color.black
                    .opacity(dim)
                    .ignoresSafeArea()
                    .allowsHitTesting(dim > 0)
                    .accessibilityHidden(true)
            }
        }
        .onChange(of: dim > 0, initial: true) { _, covers in
            if sheet.coversReader != covers { sheet.coversReader = covers }
        }
    }

    private var dim: CGFloat {
        guard !pull.isActive, isPlayerUp, let top = sheet.drawnTop, screen.width > 0, screen.height > 0 else { return 0 }
        let geometry = PlayerPullGeometry.forPlayerSheet(
            capsule: CGRect(x: 0, y: screen.height, width: 0, height: 0), screen: screen,
            dynamicTypeSize: dynamicTypeSize, bottomInset: bottomInset)
        let share = PlayerPullGeometry.sheetShare(top: top, compactTop: geometry.compactTop, largeTop: geometry.largeTop)
        return PlayerPullGeometry.largeDim * min(share, sheet.travel)
    }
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
