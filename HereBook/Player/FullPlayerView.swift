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
/// The reader's headphones open it compact; the mini player and 听书 open it large. A swipe
/// up expands it, a swipe down goes to compact, then away; the large layout closes as the
/// sheet is dragged down, the expand played backwards (decision 74, `PlayerCollapse`). In
/// iPhone landscape the system shows the sheet full height, and the large layout shows.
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
    /// A drag down from the large height under way: how far the large layout has closed
    /// toward compact (`PlayerCollapse`).
    @State private var drag = PlayerSheetDrag()
    /// The cover and title block's room as laid out, frame by frame while it opens or closes:
    /// at compact, anything left of it is a room a drag left open, closing.
    @State private var headerRoom: CGFloat = 0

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
        onSheetFrame: ((CGRect?) -> Void)? = nil, onDetentChange: ((PlayerDetent) -> Void)? = nil
    ) {
        _detent = State(initialValue: opening)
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
            // goes: the large layout follows a drag down (`PlayerSheetDrag`).
            Color.clear
                .ignoresSafeArea()
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    sheetHeightChanged(height)
                }
            if let onSheetFrame {
                Color.clear
                    .ignoresSafeArea()
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                        #if DEBUG
                        Self.logger.debug(
                            "Sheet frame: \(frame.minX, format: .fixed(precision: 1)), \(frame.minY, format: .fixed(precision: 1)), \(frame.width, format: .fixed(precision: 1)) × \(frame.height, format: .fixed(precision: 1))")
                        #endif
                        onSheetFrame(frame)
                    }
            }
        }
        // The selection is derived from `detent`, so a new compact height keeps compact
        // selected and the sheet moves to it.
        .presentationDetents(
            pages.isEmpty ? [.height(compactHeight), .large] : [.large], selection: selection)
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
        .onChange(of: showsCompactLayout, initial: true) { _, compact in
            if compact { drag = PlayerSheetDrag() }
            onDetentChange?(compact ? .compact : .large)
        }
        #if DEBUG
        .onChange(of: compactHeight, initial: true) { _, height in
            logCompactHeight(height)
        }
        #endif
        .onDisappear {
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
    /// in this process, else the estimate, under the top bar; not capped while a room a drag
    /// left open still closes, so the sheet holds the controls whole (`PlayerCollapse`).
    private var compactHeight: CGFloat {
        PlayerSheetHeight.compact(
            column: columnHeight ?? PlayerSheetHeight.remembered[dynamicTypeSize] ?? PlayerSheetHeight.estimatedColumn,
            bar: PlayerSheetHeight.bar, screenHeight: screenHeight, roomClosing: isRoomClosing)
    }

    /// At compact, part of the cover and title block's room is still laid out: a collapse let
    /// go before the drag had closed it (`PlayerCollapse`).
    private var isRoomClosing: Bool {
        showsCompactLayout && headerRoom >= 1
    }

    private var selection: Binding<PresentationDetent> {
        Binding(
            get: { detent.presentationDetent(compactHeight: compactHeight) },
            set: { detent = PlayerDetent($0) })
    }

    /// The compact column laid out in the scroll view (`size` is `.zero` for the sheet's
    /// first pass, which has no viewport yet): a measurement while the compact layout shows,
    /// also frame by frame while a room a drag left open above it closes after a collapse, so
    /// the sheet comes down with it (`PlayerCollapse`). Kept for the next open at this text
    /// size once that room has closed, unless the notice or an error grows it now.
    private func columnLaidOut(_ size: CGSize) {
        guard showsCompactLayout, PlayerSheetHeight.accepts(width: size.width) else { return }
        columnHeight = size.height
        if !isRoomClosing, PlaybackNotices.shared.shown == nil, model.playing.lastError == nil {
            PlayerSheetHeight.remembered[dynamicTypeSize] = size.height
        }
    }

    /// Whether the large layout follows a drag down: it shows, and the drag can end at the
    /// compact height (portrait, compact width, no page pushed); not under Reduce Motion.
    private var followsDrag: Bool {
        !reduceMotion && !showsCompactLayout && horizontalSizeClass == .compact
            && PlayerDetent.showsCompactLayout(
                at: .compact, hasPushedPage: !pages.isEmpty, isLandscapePhone: verticalSizeClass == .compact)
    }

    /// The large layout closes with a drag down, step by step as the sheet's height changes;
    /// let go back at large, it opens again, animated (the cover after its room,
    /// `collapsingHeader`).
    private func sheetHeightChanged(_ height: CGFloat) {
        var next = drag
        next.measured(height: height, compactHeight: compactHeight, follows: followsDrag)
        guard next != drag else { return }
        if next.returnsToRest(from: drag) {
            withAnimation(PlayerCollapse.animation) { drag = next }
        } else {
            drag = next
        }
    }

    #if DEBUG
    private func logCompactHeight(_ height: CGFloat) {
        let column = columnHeight.map { String(format: "%.1f", $0) } ?? "–"
        let cap = screenHeight > 0 ? String(format: "%.0f", (PlayerSheetHeight.maximumShare * screenHeight).rounded(.down)) : "none"
        Self.logger.info(
            "Compact height: column \(column, privacy: .public), bar \(PlayerSheetHeight.bar, format: .fixed(precision: 0)), cap \(cap, privacy: .public) → \(height, format: .fixed(precision: 0)) (\(String(describing: dynamicTypeSize), privacy: .public))")
    }
    #endif

    /// The compact layout shows, or a drag down has closed the large one to the same column:
    /// the title row is in the top bar and the state's word between the times, as the expand
    /// takes them away when the room starts opening (`PlayerCollapse`).
    private var looksCompact: Bool {
        showsCompactLayout || drag.collapse >= 1
    }

    // MARK: - Header row

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(role: .close) { dismiss() }
        }
        if let book = model.playing.book {
            if looksCompact {
                ToolbarItem(placement: .principal) {
                    header(book, playing: model.playing)
                }
                // No glass capsule behind the text (seen on iOS 27 with the reader's title).
                .sharedBackgroundVisibility(.hidden)
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Open in Reader", systemImage: "book") {
                    readerBookID = book.bookID
                    dismiss()
                }
            }
        }
    }

    /// The compact header (decision 75): the chapter's title over the sentence read aloud,
    /// like a song's title over its lyric, each on one line, truncated at the end; the book's
    /// title stands in for an untitled chapter and its author for a sentence not known yet.
    /// A new sentence fades in. With Show Sentence as Lyrics off, the book's title over its
    /// author. Its type stops growing at xxxLarge (the top bar's height is fixed); held, it
    /// shows the first line in the Large Content Viewer.
    private func header(_ book: OpenBook, playing: NowPlayingParts) -> some View {
        let lyrics = model.settings.showsSentenceLyrics
        let title = lyrics ? Self.mainLine(book, playing: playing) : book.title
        let author = book.author.flatMap { $0.isEmpty ? nil : $0 }
        let line = lyrics ? playing.sentenceText ?? author : author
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

    /// One column for both heights, so the controls keep their identity: at large the cover
    /// and the title block open above them and the voice, cloud status and buffer bar fade in
    /// below; at compact they go again, the expand played backwards (`PlayerCollapse`). The
    /// cover and title block are always there, their height opening and closing from their
    /// top (`collapsingHeader`), so the controls slide with their bottom edge; the cover fades
    /// in once its room is open and is gone before the room starts closing, so nothing of it
    /// is ever cut by the closing edge or shows over the controls. `collapse` is 0 at large, 1
    /// at compact, and between while a drag down closes the large layout.
    ///
    /// Let go toward compact before the drag had closed the room, the column closes what is
    /// left (after the cover has gone, if it had not) while the sheet comes down with it (the
    /// compact height is the column as laid out). The column draws past the scroll view's
    /// bounds meanwhile (the sheet clips it at its edge as drawn), so no frame in which the
    /// sheet is drawn taller than it is laid out cuts the controls off, an empty sheet.
    private func player(_ book: OpenBook) -> some View {
        let playing = model.playing
        let compact = showsCompactLayout
        let collapse = compact ? 1 : drag.collapse
        // Read as the compact layout comes in, before the drag starts over.
        let change = compact && drag.fade < 1 ? PlayerCollapse.closingAfterFade : PlayerCollapse.animation
        return ScrollView {
            VStack(spacing: 0) {
                collapsingHeader(book, playing: playing, isCollapsed: compact, collapse: collapse)
                column(playing, compact: compact, collapse: collapse)
            }
            .padding(.horizontal, 24)
            .padding(.top, PlayerCollapse.interpolate(PlayerCollapse.topPadding, collapse))
            .padding(.bottom, PlayerCollapse.interpolate(PlayerCollapse.bottomPadding, collapse))
            .animation(.default, value: PlaybackNotices.shared.shown?.id)
            .animation(reduceMotion ? nil : change, value: compact)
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

    /// The cover and the title block, with the large column's spacing under them. Collapsed
    /// (compact), it is no height at all, clipped, transparent, untouchable and hidden from
    /// VoiceOver; its height opens and closes from its top, laid out whole and clipped, so
    /// nothing in it is squeezed as it goes. Its opacity is not animated with the height
    /// (ORCH F4 polish: a cover fading with its room drew over the progress bar and Play;
    /// requests-11: a title fading while its room closed was cut by the closing edge):
    /// expanding, and let go back at large after a drag, it fades in after the room has
    /// opened; a drag down fades it out over its first points with the room still whole, and
    /// let go toward compact before that, whatever is left of it goes at once, quickly, the
    /// room waiting for it (`PlayerCollapse`).
    private func collapsingHeader(
        _ book: OpenBook, playing: NowPlayingParts, isCollapsed: Bool, collapse: CGFloat
    ) -> some View {
        RevealedHeight(fraction: 1 - collapse) {
            VStack(spacing: 24) {
                BookCoverView(bookID: book.bookID, side: 220)
                titleBlock(book, playing: playing)
            }
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
            .opacity(isCollapsed ? 0 : PlayerCollapse.opacity(drag.fade))
            .animation(
                reduceMotion ? nil : isCollapsed ? PlayerCollapse.coverFadeOut : PlayerCollapse.coverFadeIn,
                value: isCollapsed)
            // Back at rest after a drag: after the room, as expanding. A drag's own steps are
            // followed as they come.
            .animation(reduceMotion || !drag.isAtRest ? nil : PlayerCollapse.coverFadeIn, value: drag.isAtRest)
        }
        .clipped()
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            headerRoom = height
        }
        .allowsHitTesting(!isCollapsed)
        .accessibilityHidden(isCollapsed)
    }

    /// The progress, the moves, the notice, Speed and Sleep Timer and the last error at both
    /// heights; at large, the voice, cloud status and buffer bar under them.
    private func column(_ playing: NowPlayingParts, compact: Bool, collapse: CGFloat) -> some View {
        VStack(spacing: PlayerCollapse.interpolate(PlayerCollapse.spacing, collapse)) {
            // With Show Sentence as Lyrics off, the large title block says the state.
            PlayerChapterProgress(
                stateWord: looksCompact || model.settings.showsSentenceLyrics
                    ? PlayerStateText.word(for: playing.state) : nil)

            PlayerTransportControls(collapse: collapse)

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

            if !compact {
                lowerSection(playing)
                    .opacity(PlayerCollapse.opacity(collapse))
                    .transition(.opacity)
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
                PlayerSleepTimerMenu()
            }
            VStack(spacing: 12) {
                PlayerSpeedButton()
                PlayerSleepTimerMenu()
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
