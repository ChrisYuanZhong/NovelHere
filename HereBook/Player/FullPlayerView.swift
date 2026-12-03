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
///   two times, go back, play/pause and Stop (decision 68: while the book has a listening
///   position; its room kept), go forward, then Speed and Sleep Timer. The Play First notice
///   and the last failed command show there too, and the sheet grows while they do. Its
///   height is the top bar's plus the column's, both measured as laid out
///   (`PlayerSheetHeight`), at most 55% of the screen; the rest is a swipe up away.
/// - **Large**, the whole player: cover, the chapter, the sentence read aloud and the author
///   (decision 75; with Show Sentence as Lyrics off, the book, its author, and the chapter
///   after the play state's word), the time in the chapter, the moves (go back,
///   play/pause and Stop, go forward; previous / next chapter), speed (a popover, design-2
///   §1.10) and sleep timer, the voice and the cloud's health with the retry tap, the buffer
///   bar, the last failed command. The Play First notice shows under the transport controls
///   and the "From download" status line under the voice (FINAL v4; design-3 §8.9); both
///   open Play First. The voice row opens 语音配置 in the sheet's own stack, as 听书's does
///   (requests-4 decision 29); Back returns to the player, and while it is pushed only the
///   large height is offered.
///
/// It shows any open book, one with no listening position too (Play, no Stop; decision 68):
/// after a Stop it stays up with Play, which starts at the reading progress.
///
/// The reader's headphones open it compact; the mini player and 听书 open it large; a swipe
/// up on the reader's bar presents it under the finger, its top following the finger until
/// the lift settles it (decision 79, `PlayerPull`). A swipe
/// up expands it, a swipe down goes to compact, then away; between the two heights the
/// layout follows the sheet's height under the finger, both ways, and the sheet's settle
/// once let go (decision 76, `PlayerCollapse`). In iPhone landscape the system shows the
/// sheet full height, and the large layout shows.
/// While open, it reports its frame on screen and its height to whoever presented it (the
/// reader keeps the text it follows above it). Over the reader the compact sheet is nonmodal
/// (addendum A5, `PlayerOverReader`): the reader stays usable under it; elsewhere, and at
/// the large height, it is modal.
struct FullPlayerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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

    @State private var detent: PlayerDetent
    /// The compact column's height as last laid out while it showed: the sheet follows it
    /// (the notice or an error grows it).
    @State private var columnHeight: CGFloat?
    /// The pages pushed in the sheet: the voice page is the one way in.
    @State private var pages: [Page] = []
    /// The book to show in the reader once this sheet is gone: the reader is a full-screen
    /// cover of the same root, which cannot come up while the sheet is still on screen.
    @State private var readerBookID: String?
    @State private var showsPlayFirst = false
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
    /// The column's size as last laid out, measured once a settle is over.
    @State private var lastColumnSize: CGSize?
    /// The sheet's height as drawn while the system settles it (`PlayerSheetMotion`).
    @State private var motion = PlayerSheetMotion()
    /// The reader bar's swipe up, whose finger the sheet's top follows (decision 79).
    private let pull: PlayerPull?
    /// The layout height the pull asks for while its finger is on the bar (`PlayerPullDetent`,
    /// selected then); nil otherwise. Once let go, the pull's detent stays offered, not
    /// selected, until the next update (`isPullDetentOffered`).
    @State private var pullHeight: CGFloat?
    @State private var isPullDetentOffered = false
    /// The sheet's layout height and its drawn frame, as last reported (for the pull).
    @State private var layoutHeight: CGFloat?
    @State private var drawnFrame: CGRect?

    private var travel: CGFloat { follow.travel }

    #if DEBUG
    private static let logger = Logger(subsystem: "com.chriszhong.HereBook", category: "Player")
    #endif

    /// The pages the player pushes in its own stack.
    enum Page: Hashable {
        /// 语音配置 (`ConfigListView`), from the voice row.
        case voices
    }

    init(
        opening: PlayerDetent = .large, screenHeight: CGFloat = 0, isNonmodalAtCompact: Bool = false,
        pull: PlayerPull? = nil,
        onSheetFrame: ((CGRect?) -> Void)? = nil, onDetentChange: ((PlayerDetent) -> Void)? = nil
    ) {
        self.pull = pull
        // The pull's detent starts at the height the reader set as it presented the sheet
        // (`PlayerPullDetent.height`); not written here, where every redraw of the reader
        // comes through.
        if pull?.isDragging == true {
            _pullHeight = State(initialValue: PlayerPullDetent.height)
        }
        _detent = State(initialValue: opening)
        _follow = State(initialValue: PlayerSheetFollow(travel: opening == .compact ? 0 : 1))
        _largeHeight = State(initialValue: PlayerSheetHeight.rememberedLarge[screenHeight])
        self.screenHeight = screenHeight
        self.isNonmodalAtCompact = isNonmodalAtCompact
        self.onSheetFrame = onSheetFrame
        self.onDetentChange = onDetentChange
    }

    var body: some View {
        NavigationStack(path: $pages) {
            Group {
                if let book = model.playing.book {
                    player(book)
                } else {
                    ContentUnavailableView("Nothing Playing", systemImage: "headphones")
                }
            }
            .navigationDestination(for: Page.self) { _ in
                ConfigListView()
            }
            .toolbar { toolbar }
            .navigationBarTitleDisplayMode(.inline)
        }
        // The visible sheet above its home indicator band, in window points (probed on iOS
        // 27.1: the floating compact sheet reads 0.96 of its layout, as drawn).
        .background {
            // The sheet's layout height, which a drag between the heights changes as it
            // goes: the layout follows it (`PlayerCollapse`).
            Color.clear
                .ignoresSafeArea()
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    sheetHeightChanged(height)
                }
            // Where the system's spring of the sheet's height is read once it is let go.
            PlayerSheetMarker(motion: motion)
                .ignoresSafeArea()
                .accessibilityHidden(true)
            Color.clear
                .ignoresSafeArea()
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    #if DEBUG
                    Self.logger.debug(
                        "Sheet frame: \(frame.minX, format: .fixed(precision: 1)), \(frame.minY, format: .fixed(precision: 1)), \(frame.width, format: .fixed(precision: 1)) × \(frame.height, format: .fixed(precision: 1)) (layout \(layoutHeight ?? -1, format: .fixed(precision: 1)))")
                    #endif
                    drawnFrame = frame
                    onSheetFrame?(frame)
                }
        }
        // The selection is derived from `detent`, so a new compact height keeps compact
        // selected and the sheet moves to it.
        .presentationDetents(detents, selection: selection)
        // A swipe up anywhere on the compact sheet expands it before anything scrolls.
        .presentationContentInteraction(.resizes)
        .presentationDragIndicator(.visible)
        // Over the reader: no dimming and the reader's touches at the compact height (the
        // same detent value the detents use, so it follows the height); modal when large,
        // and in iPhone landscape, where the system shows the sheet full height.
        .presentationBackgroundInteraction(
            isNonmodalAtCompact && pages.isEmpty && verticalSizeClass != .compact
                ? .enabled(upThrough: .height(compactHeight)) : .automatic)
        .playbackNoticeUpdates()
        .sheet(isPresented: $showsPlayFirst) {
            PlayFirstSheet()
        }
        // design-2 §2.6 F2: showing a book warms the connection its Play would use (a free,
        // keyless check; nothing without consent and a usable cloud voice).
        .task(id: model.playing.book?.bookID) {
            guard let bookID = model.playing.book?.bookID else { return }
            await model.prepareToPlay(bookID: bookID, from: "Full player")
        }
        .onChange(of: pull?.state, initial: true) { _, state in
            pullChanged(state)
        }
        .onChange(of: showsCompactLayout, initial: true) { _, compact in
            followSheet()
            onDetentChange?(compact ? .compact : .large)
        }
        .onChange(of: followsDrag) {
            // A height reported while the layout did not follow (iPhone landscape) is not one
            // between the two heights: the next report is.
            sheetHeight = nil
            followSheet()
        }
        #if DEBUG
        .onChange(of: compactHeight, initial: true) { _, height in
            logCompactHeight(height)
        }
        #endif
        .onDisappear {
            motion.stop()
            onSheetFrame?(nil)
            guard let bookID = readerBookID else { return }
            readerBookID = nil
            Task { await model.openReader(bookID: bookID) }
        }
    }

    // MARK: - Heights

    /// The compact layout shows at the compact height, except in iPhone landscape, where the
    /// system shows the sheet full height, and while a page is pushed in the sheet's stack,
    /// which offers only the large height (and is modal): the reader under it is then told
    /// large, not compact.
    private var showsCompactLayout: Bool {
        PlayerDetent.showsCompactLayout(
            at: detent, hasPushedPage: !pages.isEmpty, isLandscapePhone: verticalSizeClass == .compact)
    }

    /// The compact detent: the column as measured, else as last measured at this text size
    /// in this process, else the estimate, under the top bar.
    private var compactHeight: CGFloat {
        PlayerSheetHeight.compact(
            column: columnHeight ?? PlayerSheetHeight.remembered[dynamicTypeSize] ?? PlayerSheetHeight.estimatedColumn,
            bar: PlayerSheetHeight.bar, screenHeight: screenHeight)
    }

    /// The two heights; while the reader bar's pull holds the sheet, its height too, selected.
    private var detents: Set<PresentationDetent> {
        guard pages.isEmpty else { return [.large] }
        var detents: Set<PresentationDetent> = [.height(compactHeight), .large]
        if pullHeight != nil || isPullDetentOffered { detents.insert(.custom(PlayerPullDetent.self)) }
        return detents
    }

    private var selection: Binding<PresentationDetent> {
        Binding(
            get: { pullHeight != nil ? .custom(PlayerPullDetent.self) : detent.presentationDetent(compactHeight: compactHeight) },
            set: { detent = PlayerDetent($0) })
    }

    // MARK: - The reader bar's pull (decision 79)

    /// The pull's height before the sheet has reported one: the floating sheet as measured on
    /// the iPhone 18 Pro simulator (iOS 27.2), drawn at 0.96 of its layout height, its bottom
    /// 41 points above the screen's.
    static func estimatedPullHeight(top: CGFloat, screenHeight: CGFloat) -> CGFloat {
        PlayerPull.height(
            forTop: top, reportedHeight: 100, reportedTop: screenHeight - 41 - 96,
            minimum: PlayerPull.minimumHeight, maximum: max(screenHeight - PlayerSheetTravel.estimatedLargeInset, 0))
    }

    /// The finger moved (the sheet's top goes under it) or lifted (the sheet settles where
    /// the pull points, or goes).
    private func pullChanged(_ state: PlayerPull.State?) {
        guard let state else { return }
        let height = pullHeight(forTop: state.top)
        switch state {
        case .dragging:
            #if DEBUG
            Self.logger.debug(
                "Pull: top \(state.top, format: .fixed(precision: 1)) → height \(height, format: .fixed(precision: 1)) (reported \(layoutHeight ?? -1, format: .fixed(precision: 1)) at \(drawnFrame.map { Double($0.minY) } ?? -1, format: .fixed(precision: 1)))")
            #endif
            PlayerPullDetent.height = height
            if pullHeight == nil {
                withoutAnimation { pullHeight = height }
            } else {
                pullHeight = height
                motion.invalidateDetents()
            }
        case .released(_, let velocity):
            pull?.state = nil
            let scale = drawnScale
            let large = PlayerSheetTravel.largeHeight(measured: largeHeight, screenHeight: screenHeight)
            let target = PlayerPull.target(height: height, velocity: velocity / scale, compact: compactHeight, large: large)
            pull?.letGo = target
            #if DEBUG
            Self.logger.info(
                "Pull: let go at height \(height, format: .fixed(precision: 1)), velocity \(velocity, format: .fixed(precision: 0)) → \(String(describing: target), privacy: .public)")
            #endif
            switch target {
            case .dismiss:
                dismiss()
            case .compact, .large:
                // The pull's detent stays offered while the selection moves off it, and goes
                // in a later update: taken away in the same one, the system first put the
                // sheet at another height for a frame.
                isPullDetentOffered = true
                withAnimation {
                    pullHeight = nil
                    detent = target == .large ? .large : .compact
                }
                Task {
                    isPullDetentOffered = false
                    // Let go at or under compact the layout never left it, so no settle
                    // measures the column (`sheetDrawn`): measured here, as laid out.
                    if let lastColumnSize { columnLaidOut(lastColumnSize) }
                }
            }
        }
    }

    /// The layout height that puts the sheet's top at `top`, from its last report.
    private func pullHeight(forTop top: CGFloat) -> CGFloat {
        let maximum = PlayerSheetTravel.largeHeight(measured: largeHeight, screenHeight: screenHeight) ?? .infinity
        guard let layoutHeight, let drawnFrame, layoutHeight > 0 else {
            return min(Self.estimatedPullHeight(top: top, screenHeight: screenHeight), maximum)
        }
        return PlayerPull.height(
            forTop: top, reportedHeight: layoutHeight, reportedTop: drawnFrame.minY,
            minimum: PlayerPull.minimumHeight, maximum: maximum)
    }

    /// The sheet's drawn height over its layout height (0.96 floating, 1 at large).
    private var drawnScale: CGFloat {
        guard let layoutHeight, let drawnFrame, layoutHeight > 0, drawnFrame.height > 0 else { return 0.96 }
        return drawnFrame.height / layoutHeight
    }

    /// The compact column laid out in the scroll view (`size` is `.zero` for the sheet's
    /// first pass, which has no viewport yet): a measurement while the compact layout shows
    /// whole, at rest (not while a drag or a settle has part of the large layout in it). Kept
    /// for the next open at this text size, unless the notice or an error grows it now.
    private func columnLaidOut(_ size: CGSize) {
        lastColumnSize = size
        guard showsCompactLayout, travel == 0, !follow.isSettling, pullHeight == nil,
              PlayerSheetHeight.accepts(width: size.width) else {
            return
        }
        columnHeight = size.height
        if PlaybackNotices.shared.shown == nil, model.playing.lastError == nil {
            PlayerSheetHeight.remembered[dynamicTypeSize] = size.height
        }
    }

    /// Whether the layout follows the sheet's height between the two: the sheet has both
    /// (portrait, compact width, no page pushed); not under Reduce Motion, where the layout
    /// changes once, with the height.
    private var followsDrag: Bool {
        !reduceMotion && horizontalSizeClass == .compact
            && PlayerDetent.showsCompactLayout(
                at: .compact, hasPushedPage: !pages.isEmpty, isLandscapePhone: verticalSizeClass == .compact)
    }

    /// A report of the sheet's layout height. The tallest reported while the large height is
    /// selected is that height (the system never stretches the sheet past it, and a drag
    /// down from it reports less; the selection changes as the sheet is let go, before the
    /// sheet's new height is reported), kept for later opens. The layout follows.
    private func sheetHeightChanged(_ height: CGFloat) {
        // The first report is the sheet opening: its layout is set, not animated.
        defer { hasHeight = true }
        layoutHeight = height
        guard followsDrag else {
            sheetHeight = nil
            followSheet()
            return
        }
        sheetHeight = height
        if !showsCompactLayout, height > (largeHeight ?? 0), screenHeight == 0 || height < screenHeight {
            largeHeight = height
            PlayerSheetHeight.rememberedLarge[screenHeight] = height
        }
        followSheet()
    }

    /// The sheet's travel at a layout height, while the layout follows it.
    private func followedTravel(atHeight height: CGFloat) -> CGFloat? {
        guard let large = PlayerSheetTravel.largeHeight(measured: largeHeight, screenHeight: screenHeight) else {
            return nil
        }
        return PlayerCollapse.travel(height: height, compact: compactHeight, large: large)
    }

    /// The layout goes where the sheet is: between the heights, as a finger drags it, at
    /// once; let go, with the sheet as drawn, frame by frame, through the system's own spring
    /// (`PlayerSheetFollow`, `PlayerSheetMotion`). Where the layout does not follow (iPhone
    /// landscape, regular width, Reduce Motion, or no height reported since it began to), it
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
        if let lastColumnSize { columnLaidOut(lastColumnSize) }
        log(travel, settling: false)
    }

    private func withoutAnimation(_ change: () -> Void) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
    }

    private func log(_ next: CGFloat, settling: Bool) {
        #if DEBUG
        Self.logger.debug(
            "Travel: \(next, format: .fixed(precision: 3)) at height \(sheetHeight ?? -1, format: .fixed(precision: 1)) (compact \(compactHeight, format: .fixed(precision: 0)), large \(largeHeight ?? -1, format: .fixed(precision: 1)))\(settling ? " settling" : "", privacy: .public)")
        #endif
    }

    #if DEBUG
    private func logCompactHeight(_ height: CGFloat) {
        let column = columnHeight.map { String(format: "%.1f", $0) } ?? "–"
        let cap = screenHeight > 0 ? String(format: "%.0f", (PlayerSheetHeight.maximumShare * screenHeight).rounded(.down)) : "none"
        Self.logger.info(
            "Compact height: column \(column, privacy: .public), bar \(PlayerSheetHeight.bar, format: .fixed(precision: 0)), cap \(cap, privacy: .public) → \(height, format: .fixed(precision: 0)) (\(String(describing: dynamicTypeSize), privacy: .public))")
    }
    #endif

    // MARK: - Header row

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(role: .close) { dismiss() }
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
            .sharedBackgroundVisibility(.hidden)
            ToolbarItem(placement: .primaryAction) {
                Button("Open in Reader", systemImage: "book") {
                    readerBookID = book.bookID
                    dismiss()
                }
            }
        }
    }

    /// The compact header (decision 75): the chapter's title over the sentence read aloud,
    /// like a song's title over its lyric, each on one line, truncated at the end (a long
    /// sentence shown a line at a time as it is read, `LyricLines`); the book's
    /// title stands in for an untitled chapter and its author for a sentence not known yet.
    /// A new sentence fades in. With Show Sentence as Lyrics off, the book's title over its
    /// author. Its type stops growing at xxxLarge (the top bar's height is fixed); held, it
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
                BookCoverView(bookID: book.bookID, side: 220)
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
                stateWord: showsWord ? PlayerStateText.word(for: playing.state) : nil,
                stateWordOpacity: lyrics ? 1 : PlayerCollapse.barOpacity(progress),
                stateWordRoom: lyrics ? 1 : PlayerCollapse.barRoom(progress))

            PlayerTransportControls(progress: progress)

            if let notice = PlaybackNotices.shared.shown {
                PlaybackNoticeBanner(
                    notice: notice, onPlayFirst: { showsPlayFirst = true },
                    onDismiss: { PlaybackNotices.shared.dismiss() })
            }

            speedAndSleepTimer

            if let error = playing.lastError {
                Label(error.message, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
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
            if let subtitle = PlayerStateText.subtitle(state: playing.state, chapterTitle: playing.chapterTitle) {
                Text(verbatim: subtitle)
                    .foregroundStyle(.secondary)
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

    /// Side by side while both fit on one line each; stacked at the largest text sizes.
    private var speedAndSleepTimer: some View {
        ViewThatFits {
            HStack(spacing: 12) {
                PlayerSpeedButton()
                PlayerSleepTimerButton()
            }
            VStack(spacing: 12) {
                PlayerSpeedButton()
                PlayerSleepTimerButton()
            }
        }
        .buttonStyle(.bordered)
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
            PlayerCloudStatus()
            if PlayerBufferBar.isShown(in: model) {
                PlayerBufferBar()
            }
        }
    }

    /// The voice heard, as the way into 语音配置 (the configurations 听书's row and 设置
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
