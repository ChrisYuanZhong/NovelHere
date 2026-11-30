import ListeningCoordinator
import OSLog
import SwiftUI

/// The reader's bottom bar (design.md §1.2–§1.4, §1.9, §1.13–§1.15): ‹ previous chapter |
/// ▶︎ 🎧 in a glass capsule | next chapter ›. A custom glass bar, not the system's bottom
/// toolbar, because its center turns into the chapter scrubber: holding the capsule for
/// half a second stretches its glass into a full-width track and pushes the chapter buttons
/// off the screen (the owner's push, not a fade), and the finger slides on without lifting.
/// This is the one exception to PLAN §10's "glass comes only from standard components"; it
/// uses `Glass.regular` only. Its metrics match the system bar it replaced (measured on the
/// iPhone 18 Pro simulator: 48-point circles 28 points from the sides, a 106 × 48 capsule).
///
/// Its whole band takes touches, from 8 points above the bar to the screen's bottom edge,
/// so a slightly missed tap never turns a page or toggles the bars. The icons keep their
/// size whatever Dynamic Type says, as system bar items do; the chapter buttons show the Large
/// Content Viewer at accessibility sizes. With VoiceOver on, the hold is off and the capsule holds an
/// adjustable "Position in Chapter" item instead. It owns the scrubber's three haptics.
struct ReaderBottomBar: View {
    let reader: ReaderModel
    /// Opens the full player (the reader presents it).
    let showsPlayer: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn
    @Environment(\.layoutDirection) private var layoutDirection
    @Namespace private var glass
    /// A finger is on the capsule (from touch-down; reset on lift and on cancellation).
    @GestureState private var isHolding = false
    /// A hold was recognized: the center buttons' actions do nothing until 300 ms after it
    /// ends.
    @State private var didHold = false
    @State private var holdRelease: Task<Void, Never>?
    /// The full-width bar on screen, and the capsule (whose center stands for the finger
    /// when the hold is recognized: a long press reports no place).
    @State private var barFrame = CGRect.zero
    @State private var capsuleFrame = CGRect.zero

    static let sideMargin: CGFloat = 28
    static let circleSize: CGFloat = 48
    /// Each of the capsule's two buttons.
    static let capsuleItem = CGSize(width: 53, height: 48)
    /// The line inside the stretched track starts this far from its ends.
    static let lineInset: CGFloat = 20
    /// The chapter buttons go this far beyond the screen's edge while scrubbing.
    static let pushGap: CGFloat = 8

    private static let hapticsLogger = Logger(subsystem: "com.chrisyuanzhong.HereBook", category: "Haptics")

    var body: some View {
        let scrubbing = reader.isScrubbing
        GlassEffectContainer(spacing: 8) {
            ZStack {
                previousChapter
                    .frame(maxWidth: .infinity, alignment: .leading)
                nextChapter
                    .frame(maxWidth: .infinity, alignment: .trailing)
                center
            }
        }
        .padding(.horizontal, Self.sideMargin)
        .frame(maxWidth: .infinity)
        // The outer bar, not the morphing center: a change of the bar's width (rotation, a
        // split view) ends the scrub, the morph itself never does.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            if reader.isScrubbing, abs(frame.width - barFrame.width) > 0.5 { reader.endScrub() }
            if barFrame == .zero { reader.bottomBarShown() }
            barFrame = frame
        }
        .background { band }
        .sensoryFeedback(trigger: reader.scrubFeedback) { _, feedback in Self.haptic(for: feedback) }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.4, bounce: 0.15), value: scrubbing)
    }

    // MARK: - Chapter buttons

    private var previousChapter: some View {
        chapterButton("Previous Chapter", systemImage: "chevron.backward", towardLeading: true) {
            reader.goToChapter(reader.chapterIndex - 1)
        }
        .disabled(!isReading || reader.chapterIndex == 0)
    }

    private var nextChapter: some View {
        chapterButton("Next Chapter", systemImage: "chevron.forward", towardLeading: false) {
            reader.goToChapter(reader.chapterIndex + 1)
        }
        .disabled(!isReading || reader.chapterIndex + 1 >= reader.chapterCount)
    }

    /// A glass circle pushed out past its edge of the screen while scrubbing, on the same
    /// spring as the morph; under Reduce Motion it dissolves in place instead.
    @ViewBuilder
    private func chapterButton(
        _ title: LocalizedStringKey, systemImage: String, towardLeading: Bool, action: @escaping () -> Void
    ) -> some View {
        let scrubbing = reader.isScrubbing
        if !(scrubbing && reduceMotion) {
            let push = Self.sideMargin + Self.circleSize + Self.pushGap
            Button(title, systemImage: systemImage, action: action)
                .labelStyle(.iconOnly)
                .font(Self.iconFont)
                .frame(width: Self.circleSize, height: Self.circleSize)
                .contentShape(.circle)
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .glassEffectTransition(.materialize)
                .dynamicTypeSize(.large)
                .accessibilityShowsLargeContentViewer()
                .offset(x: scrubbing && !reduceMotion ? (towardLeading ? -push : push) : 0)
                .allowsHitTesting(!scrubbing)
                .accessibilityHidden(scrubbing)
        }
    }

    // MARK: - Center

    /// The capsule, or the stretched track: one glass shape morphing between them (the same
    /// glass ID; under Reduce Motion two IDs that dissolve). The container stays across the
    /// morph, so the hold's gesture keeps tracking.
    private var center: some View {
        ZStack {
            if reader.isScrubbing {
                ScrubTrackView(reader: reader)
                    .frame(maxWidth: .infinity)
                    .frame(height: Self.capsuleItem.height)
                    .glassEffect(.regular, in: .capsule)
                    .glassEffectID(reduceMotion ? "track" : "center", in: glass)
                    .glassEffectTransition(reduceMotion ? .materialize : .matchedGeometry)
            } else {
                capsule
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .glassEffectID("center", in: glass)
                    .glassEffectTransition(reduceMotion ? .materialize : .matchedGeometry)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { capsuleFrame = $0 }
            }
        }
        // The gap between the two icons takes the hold too, enabled or not.
        .contentShape(.capsule)
        .simultaneousGesture(hold, including: isVoiceOverOn ? .subviews : .all)
        .onChange(of: isHolding) { _, holding in
            if !holding { holdEnded() }
        }
    }

    private var capsule: some View {
        HStack(spacing: 0) {
            playPause
            if isVoiceOverOn { positionInChapter }
            Button("Now Playing", systemImage: "headphones") {
                guard !didHold else { return }
                showsPlayer()
            }
            .disabled(reader.app.nowPlaying.book == nil)
            .modifier(CapsuleItem())
        }
    }

    @ViewBuilder
    private var playPause: some View {
        if reader.isPlayingHere {
            Button("Pause", systemImage: "pause.fill") { togglePlayback() }
                .modifier(CapsuleItem())
        } else {
            Button("Play", systemImage: "play.fill") { togglePlayback() }
                .disabled(!isReading)
                .modifier(CapsuleItem())
        }
    }

    private func togglePlayback() {
        guard !didHold else { return }
        Task { await reader.playOrPause() }
    }

    /// VoiceOver's alternative to the hold (design.md §1.15): an adjustable item with the
    /// track's label, a page (or a tenth of the chapter) per adjustment. Each one saves once
    /// and stops following, like a scrub; no haptic.
    @ViewBuilder
    private var positionInChapter: some View {
        if let span = reader.chapterSpan {
            Text(verbatim: span.label)
                .font(.caption2.monospacedDigit())
                .lineLimit(1)
                .dynamicTypeSize(.large)
                .padding(.horizontal, 4)
                .frame(minHeight: Self.capsuleItem.height)
                .accessibilityElement()
                .accessibilityLabel(Text("Position in Chapter"))
                .accessibilityValue(span.accessibilityValue ?? "")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: reader.adjustChapterPosition(forward: true)
                    case .decrement: reader.adjustChapterPosition(forward: false)
                    @unknown default: break
                    }
                }
        }
    }

    // MARK: - The hold

    /// Half a second within 10 points (UIKit's long-press defaults), then a drag without
    /// lifting. A shorter tap is a normal button tap.
    private var hold: some Gesture {
        LongPressGesture(minimumDuration: 0.5, maximumDistance: 10)
            .onEnded { _ in holdRecognized() }
            .sequenced(
                before: DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .onChanged { reader.scrubMoved(toX: $0.location.x, from: $0.startLocation.x) }
            )
            .updating($isHolding) { _, holding, _ in holding = true }
    }

    private func holdRecognized() {
        didHold = true
        holdRelease?.cancel()
        let bar = ScrubBar(
            minX: barFrame.minX, maxX: barFrame.maxX,
            track: max(barFrame.width - 2 * (Self.sideMargin + Self.lineInset), 1),
            rightToLeft: layoutDirection == .rightToLeft)
        _ = reader.beginScrub(atX: capsuleFrame.midX, bar: bar)
    }

    /// The finger lifted, or the system canceled the gesture (SwiftUI calls no `onEnded`
    /// then; the gesture state resets either way). Ending is idempotent.
    private func holdEnded() {
        reader.endScrub()
        guard didHold else { return }
        holdRelease = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            didHold = false
        }
    }

    // MARK: - Band, haptics

    /// Takes every touch from 8 points above the bar to the screen's bottom edge, so no tap
    /// near the bar reaches the page (an edge turn) or toggles the bars. Buttons win over
    /// it; the capsule's hold is simultaneous; the home indicator's gestures are the system's.
    private var band: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture {}
            .accessibilityHidden(true)
            .padding(.top, -8)
            .ignoresSafeArea(edges: .bottom)
    }

    /// The scrubber's haptics (design.md §4.1 H1–H3): a light impact when the hold opens it,
    /// a selection tick per page (thinned to one per 40 ms by the session), a rigid impact on
    /// arriving at the chapter's real start or end. Nothing on release.
    private static func haptic(for feedback: ScrubFeedback) -> SensoryFeedback? {
        #if DEBUG
        hapticsLogger.debug("Haptics: \(String(describing: feedback.kind), privacy: .public)")
        #endif
        switch feedback.kind {
        case .none: return nil
        case .began: return .impact(weight: .light)
        case .step: return .selection
        case .start, .end: return .impact(flexibility: .rigid, intensity: 0.7)
        }
    }

    private var isReading: Bool { reader.phase == .reading }

    /// The bar's symbols, at the system bottom bar's size.
    static let iconFont = Font.system(size: 21, weight: .medium)
}

/// One of the capsule's two buttons: an icon at the system bar's size, which Dynamic Type
/// leaves alone. No Large Content Viewer here (design.md §1.2's fallback, decided on the
/// simulator at AX5): its own long press took the capsule's hold, so the scrubber never
/// opened and the viewer followed the finger instead. At large sizes play/pause and Now
/// Playing stay reachable through the full player and VoiceOver; the chapter buttons keep
/// their viewer.
private struct CapsuleItem: ViewModifier {
    func body(content: Content) -> some View {
        content
            .labelStyle(.iconOnly)
            .font(ReaderBottomBar.iconFont)
            .frame(width: ReaderBottomBar.capsuleItem.width, height: ReaderBottomBar.capsuleItem.height)
            .contentShape(Rectangle())
            .buttonStyle(.plain)
            .dynamicTypeSize(.large)
    }
}
