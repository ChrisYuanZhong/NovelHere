import CoreModel
import Listening
import ListeningCoordinator
import OSLog
import SwiftUI

/// The full player, a sheet (PLAN 10) at two heights (requests-10 decision 65):
///
/// - **Compact**, a control panel that ends just under Speed and Sleep Timer: the chapter's
///   title over the sentence read aloud (decision 75's fake lyric; with Show Sentence as
///   Lyrics off, the book's title over its author) in the top bar between Close and Open in
///   Reader, the chapter's progress with the play state's word between the
///   two times, go back, play/pause and Stop (decisions 68, 95: while the book has a listening
///   position; otherwise it leaves the row and Play centers), go forward, then Speed and
///   Sleep Timer. The Play First notice and the last failed command show there too, and the
///   sheet grows while they do. Its
///   height is the top bar's plus the column's as laid out (the column as this sheet lays
///   it out; the top bar as an earlier sheet at this text size laid it out,
///   `PlayerSheetHeight`), at most 55% of the screen; the rest is a swipe up away.
/// - **Large**, the whole player: cover, the chapter, the sentence read aloud and the author
///   (decision 75; with Show Sentence as Lyrics off, the book, its author, and the chapter
///   after the play state's word), the time in the chapter, the moves (go back,
///   play/pause and Stop, go forward; previous / next chapter), speed (a popover, design-2
///   §1.10) and sleep timer, the voice and the cloud's health with the retry tap, the buffer
///   bar, the last failed command. The Play First notice shows under the transport controls
///   and the "From download" status line under the voice (FINAL v4; design-3 §8.9); both
///   open Play First. The voice row opens 服务器语音 in the sheet's own stack, as 听书's does
///   (requests-4 decision 29); Back returns to the player, and while it is pushed only the
///   large height is offered.
///
/// It shows any open book, one with no listening position too (Play, no Stop; decision 68):
/// after a Stop it stays up with Play, which starts at the reading progress.
///
/// The reader's headphones open it compact; the mini player and 听书 open it large; a swipe
/// up on the reader's bar pulls a preview of it out of the bar's capsule, and it is
/// presented where the preview comes to rest (decision 82, `PlayerPull`, `PlayerPullPanel`).
/// A swipe
/// up expands it, a swipe down goes to compact, then away; between the two heights the
/// layout follows the sheet's height under the finger, both ways, and the sheet's settle
/// once let go (decision 76, `PlayerCollapse`). In iPhone landscape the system shows the
/// sheet full height, and the large layout shows. On an iPad the layout changes with the
/// height, without following it; an iPad window at regular width before iPadOS 26 shows the
/// sheet as a card in the middle of the screen, at the large height only (`SheetPlacement`).
/// While open, it reports its frame on screen and its height to whoever presented it (the
/// reader keeps the text it follows above it). Over the reader the compact sheet is nonmodal
/// (addendum A5, `PlayerOverReader`): the reader stays usable under it; elsewhere, and at
/// the large height, it is modal. It paints its own background at its large layout's share
/// (`PlayerSheetBackground`: the system's turns green over the reader's cover), and over the
/// reader the reader draws the dimming (`drawsOwnDimming`).
struct FullPlayerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    /// The screen's height, for the compact height's cap; 0 while unknown (no cap).
    private let screenHeight: CGFloat
    /// The sheet's frame in window points, the floating sheet's scale included (what it
    /// covers on screen), as it changes; nil once it is gone.
    private let onSheetFrame: ((CGRect?) -> Void)?
    /// The view under the sheet stays usable at the compact height (the reader's player).
    private let isNonmodalAtCompact: Bool
    /// The height whose layout shows, now and as it changes (compact only while the compact
    /// layout shows: not in iPhone landscape).
    private let onDetentChange: ((PlayerDetent) -> Void)?
    /// The view under the sheet draws the dimming itself (the reader's
    /// `ReaderPlayerDimming`), where the sheet has both heights (portrait, compact width):
    /// the system dims it at no height then.
    private let drawsOwnDimming: Bool
    /// The layout's share of the large height (`travel`) as it changes, for the dimming.
    private let onTravelChange: ((CGFloat) -> Void)?
    /// Keeps the sheet unseen as it comes, when a pull's panel is under it (decision 82).
    private let reveal: PlayerSheetReveal?
    /// The close button, or Open in Reader for the book given: whether the presenter closes
    /// the sheet itself, back into where it came out of (decision 82); otherwise it slides
    /// away as the system dismisses it.
    private let onClose: ((_ openingReaderFor: String?) -> Bool)?

    @State private var detent: PlayerDetent
    /// The compact column's height as last laid out while it showed: the sheet follows it
    /// (the notice or an error grows it).
    @State private var columnHeight: CGFloat?
    /// The pages pushed in the sheet: the voice page is the one way in.
    @State private var pages: [Page] = []
    /// The book to show in the reader once this sheet is gone: the reader is a full-screen
    /// cover of the same root, which cannot come up while the sheet is still on screen.
    @State private var readerBookID: String?
    @Environment(\.systemColorScheme) private var systemColorScheme
    @State private var showsPlayFirst = false
    /// Play with Other Apps and Book Volume, while they are saved.
    @State private var pending = PendingChanges()
    /// How far the layout is from compact (0) to large (1): the sheet's travel between its
    /// heights, followed as a finger drags it and as it settles (`PlayerCollapse`,
    /// `PlayerSheetFollow`).
    @State private var follow: PlayerSheetFollow
    /// The sheet's layout height as last reported while the layout follows it (nil while it
    /// does not: a height reported in iPhone landscape is not one between the two heights).
    @State private var sheetHeight: CGFloat?
    /// Whether the sheet has reported a height yet: until then the layout is set, not
    /// animated (the sheet opening shows its height's layout from its first frame).
    @State private var hasHeight = false
    /// The large height as measured in this sheet: the tallest report.
    @State private var largeHeight: CGFloat?
    /// The column's size as last laid out, and the travel it was laid out at: measured once a
    /// settle is over if it was laid out there (the settle's last frame may not have been).
    @State private var lastColumnSize: (size: CGSize, travel: CGFloat)?
    /// The scroll view's container's height as last laid out (`barRested`).
    @State private var lastContainerHeight: CGFloat?
    /// The sheet's layout height as last reported, whether the layout follows it or not.
    @State private var lastSheetLayoutHeight: CGFloat?
    /// The whole player's height as measured in this sheet, where it is a card in the middle
    /// of the screen (`fitCard`).
    @State private var cardHeight: CGFloat?
    /// The wait for the card and its scroll view to stay put before the player is measured.
    @State private var cardFitting: Task<Void, Never>?
    /// The wait for the sheet and its scroll view to stay put before the top bar is read.
    @State private var barLearning: Task<Void, Never>?
    /// The top bar measured in this sheet at rest at compact, by text size: the next sheet's
    /// and the pull's panels' once this one has gone (`PlayerSheetHeight.rememberedBar`).
    @State private var measuredBars: [DynamicTypeSize: CGFloat] = [:]
    /// The sheet's height as drawn while the system settles it (`PlayerSheetMotion`).
    @State private var motion = PlayerSheetMotion()
    /// The floating sheet's frame, learned once it has stayed put (`sheetFrameChanged`).
    @State private var floatingLearning: Task<Void, Never>?
    /// Set for the pull's preview of the player, drawn in the pull's panel, not a sheet
    /// (decision 82, `PlayerPullPanel`): its large layout share, set by the panel from its
    /// height as drawn. The preview keeps one layout height, as the sheet keeps its own while
    /// its drawn height moves (a layout height changed at every frame moved the scroll view's
    /// content for a frame as the panel settled, seen). Nothing in it is touched, and it does
    /// nothing of its own (no warming of the connection).
    private let previewTravel: CGFloat?
    private var isPreview: Bool { previewTravel != nil }
    /// The preview's content under its bar, moved to where the sheet has it, and what is told
    /// of its bar as laid out (`PlayerSheetBar`).
    private let previewContentShift: CGFloat
    private let onPreviewBar: ((PlayerSheetBar.Place, CGFloat) -> Void)?

    private var travel: CGFloat { previewTravel ?? follow.travel }

    #if DEBUG
    private static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "Player")
    #endif

    /// The pages the player pushes in its own stack.
    enum Page: Hashable {
        /// 服务器语音 (`ConfigListView`), from the voice row.
        case voices
    }

    init(
        opening: PlayerDetent = .large, screenHeight: CGFloat = 0, isNonmodalAtCompact: Bool = false,
        previewTravel: CGFloat? = nil, previewContentShift: CGFloat = 0,
        onPreviewBar: ((PlayerSheetBar.Place, CGFloat) -> Void)? = nil, drawsOwnDimming: Bool = false,
        onSheetFrame: ((CGRect?) -> Void)? = nil, onDetentChange: ((PlayerDetent) -> Void)? = nil,
        onTravelChange: ((CGFloat) -> Void)? = nil, reveal: PlayerSheetReveal? = nil,
        onClose: ((_ openingReaderFor: String?) -> Bool)? = nil
    ) {
        self.reveal = previewTravel == nil ? reveal : nil
        self.onClose = previewTravel == nil ? onClose : nil
        self.drawsOwnDimming = drawsOwnDimming
        self.onTravelChange = onTravelChange
        self.previewTravel = previewTravel
        self.previewContentShift = previewContentShift
        self.onPreviewBar = onPreviewBar
        _detent = State(initialValue: opening)
        _follow = State(initialValue: PlayerSheetFollow(travel: opening == .compact ? 0 : 1))
        _largeHeight = State(initialValue: PlayerSheetHeight.rememberedLarge[screenHeight])
        self.screenHeight = screenHeight
        self.isNonmodalAtCompact = isNonmodalAtCompact
        self.onSheetFrame = onSheetFrame
        self.onDetentChange = onDetentChange
    }

    var body: some View {
        // Before the heights are asked for (the panel does it for its preview).
        let _ = isPreview ? () : restoreMemory()
        NavigationStack(path: $pages) {
            Group {
                if let book = model.playing.book {
                    player(book)
                } else {
                    ContentUnavailableView("Nothing Playing", systemImage: "headphones")
                }
            }
            .safeAreaPadding(.top, previewContentShift)
            .background {
                if let onPreviewBar {
                    PlayerBarReader(onBar: onPreviewBar).ignoresSafeArea()
                }
            }
            .navigationDestination(for: Page.self) { _ in
                ConfigListView()
            }
            .toolbar { toolbar }
            .navigationBarTitleDisplayMode(.inline)
            .modifier(PreviewBackground(isPreview: isPreview))
            // Space on a hardware keyboard plays or pauses, as the player's Play does: only on
            // the player's own page (the pages pushed over it have fields), never in a preview.
            .background {
                Button(model.playing.offersPause ? LocalizedStringKey("Pause") : LocalizedStringKey("Play")) {
                    Task { await model.togglePlayPause() }
                }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(isPreview || !pages.isEmpty || showsPlayFirst || model.playing.book == nil)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            // The same look over the glass and over the opaque background: the system gives a
            // sheet's content a material at compact and none at large, and the secondary
            // text's vibrant look over it changed in one frame where the sheet reached either
            // height or took the pull's panel's place (the owner, seen). The fills that
            // differ are crossfaded instead (`playerFillBlend`).
            .environment(\.backgroundMaterial, nil)
        }
        // The card's height, asked of the root by the sheet's sizing (`PlayerCardSizing`).
        .frame(idealHeight: shownCardHeight)
        // The visible sheet above its home indicator band, in window points (probed on iOS
        // 27.1: the floating compact sheet reads 0.96 of its layout, as drawn).
        .background {
            // Opaque as the layout goes large, over the system's glass (`PlayerSheetBackground`);
            // the pull's panel paints the preview's.
            if !isPreview {
                PlayerSheetBackground.color
                    .opacity(travel)
                    .ignoresSafeArea()
            }
            // The sheet's layout height, which a drag between the heights changes as it
            // goes: the layout follows it (`PlayerCollapse`).
            Color.clear
                .ignoresSafeArea()
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    sheetHeightChanged(height)
                }
            // Where the system's spring of the sheet's height is read once it is let go.
            PlayerSheetMarker(motion: motion, reveal: reveal)
                .ignoresSafeArea()
                .accessibilityHidden(true)
            Color.clear
                .ignoresSafeArea()
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    #if DEBUG
                    if !isPreview {
                        Self.logger.debug(
                            "Sheet frame: \(frame.minX, format: .fixed(precision: 1)), \(frame.minY, format: .fixed(precision: 1)), \(frame.width, format: .fixed(precision: 1)) × \(frame.height, format: .fixed(precision: 1))")
                    }
                    #endif
                    sheetFrameChanged(frame)
                }
        }
        // The selection is derived from `detent`, so a new compact height keeps compact
        // selected and the sheet moves to it.
        .presentationDetents(detents, selection: selection)
        // A card in the middle of the screen is as tall as the whole player, where it fits.
        .presentationSizing(PlayerCardSizing(fitsPlayer: SheetPlacement.shared.isCentered))
        // A swipe up anywhere on the compact sheet expands it before anything scrolls.
        .presentationContentInteraction(.resizes)
        .presentationDragIndicator(.visible)
        .presentationBackgroundInteraction(backgroundInteraction)
        .playbackNoticeUpdates()
        .sheet(isPresented: $showsPlayFirst) {
            PlayFirstSheet()
                .withAppEnvironment(model)
        }
        // design-2 §2.6 F2: showing a book warms the connection its Play would use (a free,
        // keyless check; nothing without consent and a usable cloud voice).
        .task(id: model.playing.book?.bookID) {
            guard !isPreview, let bookID = model.playing.book?.bookID else { return }
            await model.prepareToPlay(bookID: bookID, from: "Full player")
        }
        .onChange(of: showsCompactLayout, initial: true) { _, compact in
            followSheet()
            onDetentChange?(compact ? .compact : .large)
        }
        .onChange(of: travel, initial: true) { _, travel in
            if !isPreview { onTravelChange?(travel) }
        }
        // A swipe down closes the sheet into its source only from the player's own page.
        .onChange(of: pages.isEmpty, initial: true) { _, isEmpty in
            reveal?.canCollapse = isEmpty
        }
        // A drag the pull's panel took over settles at a height: the hidden sheet goes there.
        .onAppear {
            reveal?.setDetent = { next in
                withoutAnimation { detent = next }
            }
        }
        .onChange(of: screenHeight) { screenChanged() }
        .onChange(of: followsDrag) {
            // A height reported while the layout did not follow (iPhone landscape) is not one
            // between the two heights: the next report is.
            sheetHeight = nil
            followSheet()
        }
        #if DEBUG
        .onChange(of: compactHeight, initial: true) { _, height in
            if !isPreview { logCompactHeight(height) }
        }
        #endif
        .onDisappear {
            motion.stop()
            floatingLearning?.cancel()
            barLearning?.cancel()
            cardFitting?.cancel()
            // Never this sheet's own: its detent, and the panels that close it or take it
            // under a finger, are shaped for the bar it opened with.
            if !isPreview {
                PlayerSheetHeight.rememberedBar.merge(measuredBars) { _, measured in measured }
                PlayerSheetBar.shared.sheetWent()
            }
            onSheetFrame?(nil)
            guard let bookID = readerBookID else { return }
            readerBookID = nil
            Task { await model.openReaderFromPlayer(bookID: bookID) }
        }
    }

    // MARK: - Heights

    /// The compact layout shows at the compact height, except in iPhone landscape, where the
    /// system shows the sheet full height, and while a page is pushed in the sheet's stack,
    /// which offers only the large height (and is modal): the reader under it is then told
    /// large, not compact.
    private var showsCompactLayout: Bool {
        PlayerDetent.showsCompactLayout(
            at: shownDetent, hasPushedPage: !pages.isEmpty, isLandscapePhone: verticalSizeClass == .compact)
    }

    /// The height the sheet has: the selected one, except where sheets are cards in the middle
    /// of the screen (an iPad window at regular width before iPadOS 26, `SheetPlacement`),
    /// which offer only the large height (a compact one there cut the card down from its top,
    /// still in the middle). The selection is kept for a window that turns compact.
    private var shownDetent: PlayerDetent {
        SheetPlacement.shared.isCentered ? .large : detent
    }

    /// The compact detent: the column as measured, else as last measured at this text size,
    /// else the estimate, under the top bar an earlier sheet measured at this text size, else
    /// as the bar was last laid out (`PlayerSheetHeight`).
    private var compactHeight: CGFloat {
        PlayerSheetHeight.currentCompact(column: columnHeight, dynamicTypeSize: dynamicTypeSize, screenHeight: screenHeight)
    }

    /// Over the reader: no dimming and the reader's touches at the compact height (the same
    /// detent value the detents use, so it follows the height); modal when large, and in
    /// iPhone landscape, where the system shows the sheet full height. Where the reader dims
    /// itself (`drawsOwnDimming`), the system dims at no height and the reader's dimming
    /// takes its touches above compact.
    private var backgroundInteraction: PresentationBackgroundInteraction {
        // A card in the middle of the screen, at its one height: modal, as at large.
        if SheetPlacement.shared.isCentered { return .automatic }
        if ownsDimming { return .enabled(upThrough: PlayerDetent.largeHeight) }
        return isNonmodalAtCompact && pages.isEmpty && verticalSizeClass != .compact
            ? .enabled(upThrough: .height(compactHeight)) : .automatic
    }

    /// The reader draws its dimming only where the pull's panel is (an iPhone in portrait, an
    /// iPad's card from iPadOS 26), so the same test decides it here: an iPad window at
    /// compact width keeps the system's.
    private var ownsDimming: Bool {
        drawsOwnDimming
            && PlayerPullGeometry.isAvailable(horizontalSizeClass: horizontalSizeClass, verticalSizeClass: verticalSizeClass)
    }

    /// The two heights (only the large one with a page pushed, or as a card in the middle of
    /// the screen, `shownDetent`).
    private var detents: Set<PresentationDetent> {
        guard pages.isEmpty, !SheetPlacement.shared.isCentered else { return [PlayerDetent.largeHeight] }
        return [.height(compactHeight), PlayerDetent.largeHeight]
    }

    private var selection: Binding<PresentationDetent> {
        Binding(
            get: { shownDetent.presentationDetent(compactHeight: compactHeight) },
            set: { detent = PlayerDetent($0) })
    }

    // MARK: - The pull's panel (decision 82)

    /// The sheet's frame as it comes and moves. The frame at rest at compact teaches the
    /// pull's panel where the floating sheet is drawn (`FloatingSheet`): one that stayed put
    /// for `learningDelay`, the sheet itself at rest then (`PlayerSheetReveal.isAtRest`). A
    /// frame of the sheet sliding in, being swiped away or pushed back under another is none
    /// (one from a swipe down, its bottom off the screen, once had the next pull settle at
    /// compact from the bar, seen).
    private func sheetFrameChanged(_ frame: CGRect) {
        guard !isPreview else { return }
        onSheetFrame?(frame)
        learnBarAtRest()
        floatingLearning?.cancel()
        floatingLearning = nil
        guard showsCompactLayout, travel == 0, !follow.isSettling, !motion.isAnimatingHeight,
              verticalSizeClass != .compact, horizontalSizeClass == .compact else {
            learnLargeIfResting()
            return
        }
        let screenHeight = screenHeight
        floatingLearning = Task {
            try? await Task.sleep(for: Self.learningDelay)
            guard !Task.isCancelled, let reveal, reveal.isAtRest, let window = reveal.windowSize,
                  FloatingSheet.learn(
                    frame: frame, outline: motion.outline, screen: CGSize(width: window.width, height: screenHeight))
            else { return }
            PlayerSheetMemory.remember(for: window, in: model.defaults) { $0.sheet = FloatingSheet.learned[screenHeight] }
            #if DEBUG
            if let sheet = FloatingSheet.learned[screenHeight] {
                Self.logger.debug(
                    "Learned floating sheet: scale \(sheet.scale, format: .fixed(precision: 4)), bottom \(sheet.bottom, format: .fixed(precision: 1)), glass bottom \(sheet.glassBottom, format: .fixed(precision: 1)), corners \(sheet.cornerRadius, format: .fixed(precision: 1)) / \(sheet.bottomCornerRadius, format: .fixed(precision: 1)), outline \(motion.outline != nil)")
            }
            #endif
        }
    }

    /// At rest at the large height, the sheet's glass teaches the panel the large sheet's
    /// corners (`FloatingSheet.learnLarge`).
    private func learnLargeIfResting() {
        guard detent == .large, pages.isEmpty, travel == 1, !follow.isSettling, !motion.isAnimatingHeight,
              verticalSizeClass != .compact, horizontalSizeClass == .compact else {
            return
        }
        let screenHeight = screenHeight
        floatingLearning = Task {
            try? await Task.sleep(for: Self.learningDelay)
            guard !Task.isCancelled, let reveal, reveal.isAtRest, let window = reveal.windowSize,
                  let outline = motion.outline,
                  FloatingSheet.learnLarge(outline: outline, screenHeight: screenHeight)
            else { return }
            PlayerSheetMemory.remember(for: window, in: model.defaults) { $0.largeCornerRadius = outline.cornerRadius }
            #if DEBUG
            Self.logger.debug(
                "Learned large sheet corners: \(outline.cornerRadius, format: .fixed(precision: 1)) at scale \(outline.scale, format: .fixed(precision: 3))")
            #endif
        }
    }

    private static let learningDelay = Duration.milliseconds(300)

    /// The scroll view's container as laid out: the top bar is read from the last such
    /// layout once it and the sheet have stayed put (`learnBarAtRest`).
    private func containerLaidOut(height: CGFloat) {
        guard !isPreview else { return }
        lastContainerHeight = height
        learnBarAtRest()
        fitCardAtRest()
    }

    /// The card's height: as measured in this sheet, else as last measured at this text size
    /// in this process, else the estimate; nil where the sheet is no card in the middle of the
    /// screen.
    private var shownCardHeight: CGFloat? {
        guard SheetPlacement.shared.isCentered else { return nil }
        return cardHeight ?? PlayerSheetHeight.rememberedCard[dynamicTypeSize] ?? PlayerSheetHeight.estimatedCard
    }

    /// The card is measured once its height, its scroll view's and the column have stayed put
    /// for `learningDelay`: read while the card changes height, the bar was the new height
    /// less the old container, and every fit asked for a taller card (753, 866, 979, seen).
    private func fitCardAtRest() {
        guard SheetPlacement.shared.isCentered, !isPreview else { return }
        cardFitting?.cancel()
        cardFitting = Task {
            try? await Task.sleep(for: Self.learningDelay)
            guard !Task.isCancelled else { return }
            fitCard()
        }
    }

    /// Where the sheet is a card in the middle of the screen, it is made as tall as the whole
    /// player: its bar and its column as laid out, with the player's own page showing (a
    /// pushed page keeps the height). Remembered for the next open at this text size.
    private func fitCard() {
        guard SheetPlacement.shared.isCentered, pages.isEmpty,
              let sheet = lastSheetLayoutHeight, let container = lastContainerHeight,
              let column = lastColumnSize?.size, PlayerSheetHeight.accepts(width: column.width),
              let height = PlayerSheetHeight.cardHeight(sheet: sheet, container: container, column: column.height),
              height != cardHeight
        else { return }
        cardHeight = height
        PlayerSheetHeight.rememberedCard[dynamicTypeSize] = height
    }

    /// The top bar is read once nothing has moved for `learningDelay`: not the sheet's frame,
    /// not the scroll view's container, and no settle is under way. Every change starts the
    /// wait again, so no layout of the sheet coming or moving is the one read.
    private func learnBarAtRest() {
        barLearning?.cancel()
        barLearning = nil
        guard !isPreview else { return }
        barLearning = Task {
            try? await Task.sleep(for: Self.learningDelay)
            guard !Task.isCancelled else { return }
            barRested()
        }
    }

    /// The top bar as this sheet lays it out at rest at compact, kept for the next sheet and
    /// the pull's panels (not applied to this one: the panels that close it or take it under
    /// a finger are shaped for its height as it is).
    private func barRested() {
        guard showsCompactLayout, travel == 0, !follow.isSettling, !motion.isAnimatingHeight,
              let container = lastContainerHeight,
              let bar = PlayerSheetHeight.measuredBar(
                container: container, compactHeight: compactHeight, displayScale: displayScale)
        else { return }
        measuredBars[dynamicTypeSize] = bar
        guard let reveal, reveal.isAtRest, let window = reveal.windowSize else { return }
        // A notice's or an error's room is not the next launch's.
        let column = PlaybackNotices.shared.shown == nil && model.playing.shownError == nil ? columnHeight : nil
        let key = PlayerSheetMemory.textSizeKey(dynamicTypeSize)
        PlayerSheetMemory.remember(for: window, in: model.defaults) { kept in
            kept.bars[key] = bar
            if let column { kept.columns[key] = column }
        }
    }

    /// What an earlier launch learned of the sheet in this window (`PlayerSheetMemory`).
    private func restoreMemory() {
        guard let window = AppWindow.current?.bounds.size else { return }
        PlayerSheetMemory.restore(for: window, from: model.defaults)
    }

    /// The compact column laid out in the scroll view (`size` is `.zero` for the sheet's
    /// first pass, which has no viewport yet): a measurement while the compact layout shows
    /// whole, at rest (not while a drag or a settle has part of the large layout in it). Kept
    /// for the panel and the next open at this text size as it is now, the notice and an
    /// error included: the panel's preview, laid out at rest in the reader and over the tab
    /// view, measures it again as they come and go. (Kept without them, the panel's compact
    /// height fell short of the sheet's while either showed, and every arrival at compact
    /// jumped as the sheet took the panel's place.)
    private func columnLaidOut(_ size: CGSize) {
        lastColumnSize = (size, travel)
        fitCardAtRest()
        guard showsCompactLayout, travel == 0, !follow.isSettling,
              PlayerSheetHeight.accepts(width: size.width) else {
            return
        }
        columnHeight = size.height
        PlayerSheetHeight.remembered[dynamicTypeSize] = size.height
    }

    /// Whether the layout follows the sheet's height between the two: the sheet has both
    /// (an iPhone in portrait, an iPad's card from iPadOS 26, no page pushed); not under
    /// Reduce Motion, where the layout changes once, with the height. Not in an iPad window
    /// at compact width, nor before iPadOS 26 (a card in the middle of the screen, at its one
    /// height): its sheet's content is compact width too, but the panel was never matched to
    /// it. A rotation changes an iPad card's large height: the one kept is the new screen's
    /// (`screenChanged`; kept across, the landscape player showed half collapsed).
    private var followsDrag: Bool {
        guard !reduceMotion, horizontalSizeClass == .compact,
              UIDevice.current.userInterfaceIdiom == .phone
                || PlayerPullGeometry.isAvailable(horizontalSizeClass: horizontalSizeClass, verticalSizeClass: verticalSizeClass)
        else { return false }
        return PlayerDetent.showsCompactLayout(
            at: .compact, hasPushedPage: !pages.isEmpty, isLandscapePhone: verticalSizeClass == .compact)
    }

    /// The screen's height changed (an iPad turned): the large height is the new screen's, as
    /// last measured there, else its estimate, and the next report is the sheet's height there.
    private func screenChanged() {
        largeHeight = PlayerSheetHeight.rememberedLarge[screenHeight]
        sheetHeight = nil
        followSheet()
    }

    /// A report of the sheet's layout height. The tallest reported while the large height is
    /// selected is that height (the system never stretches the sheet past it, and a drag
    /// down from it reports less; the selection changes as the sheet is let go, before the
    /// sheet's new height is reported), kept for later opens. So is the first report of a sheet
    /// that opens there, lower or not: iPadOS has stood one under a navigation bar's height
    /// lower than the last (seen once, after a turn of an iPad mini), as is where a settle ends
    /// (`takeLargeHeightAtRest`). The layout follows.
    private func sheetHeightChanged(_ height: CGFloat) {
        // The first report is the sheet opening: its layout is set, not animated.
        defer { hasHeight = true }
        // The panel sets the preview's travel itself.
        guard previewTravel == nil else { return }
        lastSheetLayoutHeight = height
        fitCardAtRest()
        guard followsDrag else {
            sheetHeight = nil
            followSheet()
            return
        }
        sheetHeight = height
        if !showsCompactLayout, !hasHeight || height > (largeHeight ?? 0), screenHeight == 0 || height < screenHeight {
            largeHeight = height
            PlayerSheetHeight.rememberedLarge[screenHeight] = height
        }
        followSheet()
    }

    /// The sheet's travel at a layout height, while the layout follows it.
    private func followedTravel(atHeight height: CGFloat) -> CGFloat? {
        guard let large = PlayerSheetTravel.currentLarge(measured: largeHeight, screenHeight: screenHeight) else {
            return nil
        }
        return PlayerCollapse.travel(height: height, compact: compactHeight, large: large)
    }

    /// The layout goes where the sheet is: between the heights, as a finger drags it, at
    /// once; let go, with the sheet as drawn, frame by frame, through the system's own spring
    /// (`PlayerSheetFollow`, `PlayerSheetMotion`). Where the layout does not follow (iPhone
    /// landscape, an iPad, Reduce Motion, or no height reported since it began to), it
    /// is the height's own, changed with it: at once under Reduce Motion and as the sheet
    /// opens (before its first report), else in decision 65's expand timing.
    private func followSheet() {
        guard followsDrag, let sheetHeight, let next = followedTravel(atHeight: sheetHeight) else {
            motion.stop()
            let next: CGFloat = showsCompactLayout ? 0 : 1
            guard next != travel || follow.isSettling else { return }
            if hasHeight, !reduceMotion {
                withAnimation(PlayerCollapse.animation) { follow.set(next) }
            } else {
                withoutAnimation { follow.set(next) }
            }
            log(next, settling: false)
            return
        }
        let before = follow
        var change = PlayerSheetFollow.Change.none
        withoutAnimation { change = follow.report(next, animating: motion.isAnimatingHeight) }
        switch change {
        case .none:
            break
        case .still:
            motion.stop()
        case .settle:
            // Not laid out anew in this update: the system runs it inside the sheet's own
            // animation, which would carry the hosted UIKit views (the step buttons' menus)
            // there in its spring while the rest of the row jumped (seen at AX5).
            motion.follow { offset in
                sheetDrawn(offset: offset)
            }
        }
        if follow != before { log(next, settling: follow.isSettling) }
    }

    /// A frame of the sheet's settle: `offset` is how far its drawn height is from its layout
    /// height when the frame shows; nil once the system's spring is over.
    private func sheetDrawn(offset: CGFloat?) {
        if let offset, let sheetHeight, let drawn = followedTravel(atHeight: sheetHeight + offset) {
            withoutAnimation { follow.frame(drawn) }
            return
        }
        motion.stop()
        withoutAnimation { follow.settled() }
        takeLargeHeightAtRest()
        if let lastColumnSize, lastColumnSize.travel == travel { columnLaidOut(lastColumnSize.size) }
        learnBarAtRest()
        log(travel, settling: false)
        // The large sheet reports its frame as its settle begins, never at rest after it.
        learnLargeIfResting()
    }

    /// The sheet came to rest at the large height, lower than the one kept for this screen:
    /// that is the large height now, and the layout goes the rest of the way (else the cover
    /// and the chapter buttons stay a little short of their large size).
    private func takeLargeHeightAtRest() {
        guard !showsCompactLayout, let sheetHeight, let kept = largeHeight, sheetHeight < kept, sheetHeight > compactHeight else { return }
        largeHeight = sheetHeight
        PlayerSheetHeight.rememberedLarge[screenHeight] = sheetHeight
        withAnimation(PlayerCollapse.animation) { follow.set(1) }
    }

    private func log(_ next: CGFloat, settling: Bool) {
        #if DEBUG
        guard !isPreview else { return }
        Self.logger.debug(
            "Travel: \(next, format: .fixed(precision: 3)) at height \(sheetHeight ?? -1, format: .fixed(precision: 1)) (compact \(compactHeight, format: .fixed(precision: 0)), large \(largeHeight ?? -1, format: .fixed(precision: 1)))\(settling ? " settling" : "", privacy: .public)")
        #endif
    }

    #if DEBUG
    private func logCompactHeight(_ height: CGFloat) {
        let column = columnHeight.map { String(format: "%.1f", $0) } ?? "–"
        let cap = screenHeight > 0 ? String(format: "%.0f", (PlayerSheetHeight.maximumShare * screenHeight).rounded(.down)) : "none"
        Self.logger.info(
            "Compact height: column \(column, privacy: .public), bar \(PlayerSheetHeight.currentBar(at: dynamicTypeSize, screenHeight: screenHeight), format: .fixed(precision: 2)), cap \(cap, privacy: .public) → \(height, format: .fixed(precision: 0)) (\(String(describing: dynamicTypeSize), privacy: .public))")
    }
    #endif

    // MARK: - Header row

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            CloseButton {
                if onClose?(nil) != true { dismiss() }
            }
            // Esc on a hardware keyboard closes the player (not the pull's preview of it). Off
            // under Play First, whose Done has the key: keys go up from a presented sheet.
            .keyboardShortcut(isPreview || showsPlayFirst ? nil : .cancelAction)
        }
        if let book = model.playing.book {
            // Always there, fading out as the layout goes large (`PlayerCollapse`).
            ToolbarItem(placement: .principal) {
                PlayerTravelReader(travel: travel) { progress in
                    header(book, playing: model.playing)
                        .opacity(PlayerCollapse.barOpacity(progress))
                        .allowsHitTesting(progress == 0)
                        .accessibilityHidden(progress > 0)
                }
            }
            // No glass capsule behind the text (seen on iOS 27 with the reader's title).
            .sharedBackgroundHidden()
            ToolbarItem(placement: .primaryAction) {
                Button("Open in Reader", systemImage: "book") {
                    // Over the reader of this book, the sheet closes into the reader's bar.
                    guard onClose?(book.bookID) != true else { return }
                    guard readerBookID == nil else { return }
                    readerBookID = book.bookID
                    // The reader's page rises once the player has gone (`ReaderRise`): the
                    // system's own slide would keep it waiting.
                    let page = model.themeInEffect(systemIsDark: systemColorScheme == .dark).palette.background
                    guard let rise = reveal?.slideAway(glass: travel < 1 ? motion.outline : nil, page: page.uiColor) else {
                        dismiss()
                        return
                    }
                    model.readerRise = rise
                }
            }
        }
    }

    /// The compact header (decision 75): the chapter's title over the sentence read aloud,
    /// like a song's title over its lyric, each on one line, truncated at the end (a long
    /// sentence shown a line at a time as it is read, `LyricLines`); the book's
    /// title stands in for an untitled chapter and its author for a sentence not known yet.
    /// A new sentence fades in. With Show Sentence as Lyrics off, the book's title over its
    /// author. Its type stops growing at xxxLarge (the toolbar does not grow); held, it
    /// shows the first line in the Large Content Viewer.
    private func header(_ book: OpenBook, playing: NowPlayingParts) -> some View {
        let lyrics = model.settings.showsSentenceLyrics
        let title = lyrics ? Self.mainLine(book, playing: playing) : book.title
        let author = book.author.flatMap { $0.isEmpty ? nil : $0 }
        let line = lyrics ? playing.sentenceLine ?? playing.sentenceText ?? author : author
        return VStack(spacing: 0) {
            Text(verbatim: title)
                .font(.subheadline.weight(.semibold))
            if let line {
                Text(verbatim: line)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
                    .animation(.easeInOut(duration: Self.lyricFade), value: line)
            }
        }
        .lineLimit(1)
        .truncationMode(.tail)
        .allowsTightening(true)
        .multilineTextAlignment(.center)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityShowsLargeContentViewer {
            Text(verbatim: title)
        }
    }

    /// The players' main line (decision 75): the playing chapter's title, or the book's for
    /// an untitled chapter.
    static func mainLine(_ book: OpenBook, playing: NowPlayingParts) -> String {
        if let chapter = playing.chapterTitle, !chapter.isEmpty { return chapter }
        return book.title
    }

    /// How long a new sentence takes to fade in.
    static let lyricFade: Double = 0.25

    // MARK: - The player

    /// One column for both heights, so the controls keep their identity: going large the
    /// cover and title block's room opens above them and the voice, cloud status and buffer
    /// bar fade in below; going compact they go again, the same way backwards. Every part is
    /// a function of the large layout's share, `progress` (`PlayerCollapse`), which follows
    /// the sheet's height: 0 at compact, 1 at large, between while a finger drags the sheet
    /// or it settles. The cover and title block are always there, their room opening and
    /// closing from its top (`collapsingHeader`), so the controls slide with its bottom edge.
    ///
    /// The column draws past the scroll view's bounds (the sheet clips it at its edge as
    /// drawn), so no frame in which the sheet is drawn taller than it is laid out cuts the
    /// controls off.
    private func player(_ book: OpenBook) -> some View {
        let playing = model.playing
        return ScrollView {
            PlayerTravelReader(travel: travel) { progress in
                VStack(spacing: 0) {
                    collapsingHeader(book, playing: playing, progress: progress)
                    column(playing, progress: progress)
                }
                .padding(.horizontal, 24)
                .padding(.top, PlayerCollapse.length(PlayerCollapse.topPadding, at: progress))
                .padding(.bottom, PlayerCollapse.length(PlayerCollapse.bottomPadding, at: progress))
            }
            .animation(.default, value: PlaybackNotices.shared.shown?.id)
            .animation(reduceMotion ? nil : .default, value: playing.shownError?.message)
        }
        .scrollClipDisabled()
        .scrollBounceBehavior(.basedOnSize)
        // The column's size, paddings included, as a local size (the floating compact
        // sheet's global frames are scaled); none from the first pass, which has no viewport.
        .onScrollGeometryChange(for: CGSize.self) { geometry in
            geometry.containerSize.height > 0 ? geometry.contentSize : .zero
        } action: { _, size in
            columnLaidOut(size)
        }
        // The height the column is given: the sheet's less its top bar.
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.containerSize.height
        } action: { _, height in
            containerLaidOut(height: height)
        }
    }

    /// The cover and the title block, with the large column's spacing under them. At
    /// compact it is no height at all, transparent, untouchable and hidden from VoiceOver.
    /// Between, its room is `PlayerCollapse.headerShare` of its height, opening and closing
    /// from its top, and the cover and title block are drawn at that scale from the room's
    /// top, so they always fit it whole: they grow into it as it opens and never show past
    /// its edge or over the controls (ORCH F4 polish: a cover fading with its room drew over
    /// the progress bar and Play; requests-11: a title fading while its room closed was cut by
    /// the closing edge). They are laid out at their full size, so nothing in them is
    /// squeezed or wraps differently on the way.
    private func collapsingHeader(_ book: OpenBook, playing: NowPlayingParts, progress: CGFloat) -> some View {
        let share = PlayerCollapse.headerShare(progress)
        return RevealedHeight(fraction: share) {
            VStack(spacing: 24) {
                BookCoverView(bookID: book.bookID, title: book.title, author: book.author, side: 220)
                titleBlock(book, playing: playing)
            }
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
            .scaleEffect(max(share, 0.001), anchor: .top)
            .opacity(PlayerCollapse.headerOpacity(progress))
        }
        .clipped()
        .allowsHitTesting(progress >= 1)
        .accessibilityHidden(progress == 0)
    }

    /// The progress, the moves, the notice, Speed and Sleep Timer and the last error at both
    /// heights; going large, the voice, cloud status and buffer bar under them.
    private func column(_ playing: NowPlayingParts, progress: CGFloat) -> some View {
        let lyrics = model.settings.showsSentenceLyrics
        return VStack(spacing: PlayerCollapse.length(PlayerCollapse.spacing, at: progress)) {
            // With Show Sentence as Lyrics off, the large title block says the state: the
            // word between the times fades out as the player goes large, and its line of its
            // own, at the larger text sizes, closes with it.
            let showsWord = lyrics || PlayerCollapse.showsBarHeader(progress)
            PlayerChapterProgress(
                stateWord: showsWord ? playing.stateWord : nil,
                stateWordOpacity: lyrics ? 1 : PlayerCollapse.barOpacity(progress),
                stateWordRoom: lyrics ? 1 : PlayerCollapse.barRoom(progress))

            PlayerTransportControls(progress: progress)

            if let notice = PlaybackNotices.shared.shown {
                PlaybackNoticeBanner(
                    notice: notice, onPlayFirst: { showsPlayFirst = true },
                    onDismiss: { PlaybackNotices.shared.dismiss() })
            }

            speedAndSleepTimer

            // Not beside the words of a wait, as in the mini player (`shownError`).
            if let error = playing.shownError {
                FailureLabel(text: error.message)
                    .font(.footnote)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.playerFade)
            }

            if progress > 0 {
                lowerSection(playing)
                    .opacity(PlayerCollapse.lowerOpacity(progress))
                    .allowsHitTesting(progress >= 1)
                    .accessibilityHidden(progress < 1)
            }
        }
    }

    /// The large title block (decision 75): the chapter's title, the sentence read aloud
    /// (the fake lyric), then the book's author. The sentence keeps the room of
    /// `lyricLines` lines, centered in it, so the controls under it stay put from one
    /// sentence to the next; a longer one is cut short at the end. A new sentence fades in.
    /// With Show Sentence as Lyrics off, the book's title, its author, then the chapter after
    /// the play state's word.
    @ViewBuilder
    private func titleBlock(_ book: OpenBook, playing: NowPlayingParts) -> some View {
        if model.settings.showsSentenceLyrics {
            lyricTitleBlock(book, playing: playing)
        } else {
            bookTitleBlock(book, playing: playing)
        }
    }

    private func bookTitleBlock(_ book: OpenBook, playing: NowPlayingParts) -> some View {
        VStack(spacing: 4) {
            Text(verbatim: book.title)
                .font(.title3.weight(.semibold))
            if let author = book.author, !author.isEmpty {
                Text(verbatim: author)
                    .foregroundStyle(.secondary)
            }
            if let subtitle = PlayerStateText.subtitle(word: playing.stateWord, chapterTitle: playing.chapterTitle) {
                Text(verbatim: subtitle)
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
                    .animation(.default, value: playing.stateWord)
            }
        }
        .multilineTextAlignment(.center)
    }

    private func lyricTitleBlock(_ book: OpenBook, playing: NowPlayingParts) -> some View {
        VStack(spacing: 4) {
            Text(verbatim: Self.mainLine(book, playing: playing))
                .font(.title3.weight(.semibold))
            ZStack {
                Text(verbatim: String(repeating: "\n", count: Self.lyricLines - 1))
                    .hidden()
                    .accessibilityHidden(true)
                if let line = playing.sentenceText {
                    Text(verbatim: line)
                        .lineLimit(Self.lyricLines)
                        .truncationMode(.tail)
                        .contentTransition(.opacity)
                        .animation(.easeInOut(duration: Self.lyricFade), value: line)
                }
            }
            .foregroundStyle(.secondary)
            if let author = book.author, !author.isEmpty {
                Text(verbatim: author)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
    }

    /// The lines the large player keeps for the sentence.
    static let lyricLines = 3

    /// Side by side while both fit on one line each; stacked at the largest text sizes. One
    /// copy of each button for both arrangements, so an open popover and the speed session
    /// stay when a label's change of width changes the arrangement.
    private var speedAndSleepTimer: some View {
        RowOrColumn(spacing: 12) {
            PlayerSpeedButton()
            PlayerSleepTimerButton()
        }
        // Their fills crossfade between the glass's look and the opaque background's
        // (`playerFillBlend`).
        .buttonStyle(PlayerBorderedButtonStyle())
        // Moved as one piece while the player changes height, so the sleep timer's countdown
        // ticking mid-move does not land it where it is going.
        .geometryGroup()
    }

    private func lowerSection(_ playing: NowPlayingParts) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Divider()
            if let voice = playing.voice {
                voiceLink(voice)
            }
            OtherAppsControls(pending: pending, showsControlHelp: true)
            PlayerCloudStatus()
            if PlayerBufferBar.isShown(in: model) {
                PlayerBufferBar()
            }
        }
        .saveFailureAlert($pending.failure)
    }

    /// The voice heard, as the way into 服务器语音 (the list 听书's row and 设置
    /// open), with a chevron like a list's navigation row. The link carries the status
    /// line's "Play First" action (design-3 §8.9), as 听书's does.
    private func voiceLink(_ voice: VoiceInUse) -> some View {
        NavigationLink(value: Page.voices) {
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

/// Outside a sheet the navigation stack paints the system background; the pull's panel
/// (decision 82) shows the preview over its own glass, as the sheet shows the player.
private struct PreviewBackground: ViewModifier {
    let isPreview: Bool

    func body(content: Content) -> some View {
        if isPreview {
            content.containerBackground(.clear, for: .navigation)
        } else {
            content
        }
    }
}
