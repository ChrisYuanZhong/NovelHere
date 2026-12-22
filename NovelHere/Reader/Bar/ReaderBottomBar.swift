import Listening
import ListeningCoordinator
import OSLog
import SwiftUI
import TTSPlanning

/// Store the switches as one choice so a change is visible to the entire reader at once.
/// Existing installations keep their previous choice until the first change.
///
/// The old rule: Go Back / Go Forward excludes the other two (`Controls`). Lifted on every
/// device (`limitsCombinations`, decision 132), so all three can show at once: the owner, "let's
/// give users the freedom to choose" (2026-12-21). With the rule lifted the skip buttons are their
/// own switch (`skipButtonsAlongside`) beside the headphones and Auto Page Turn's `Controls`; with
/// it back, that switch is ignored and the choice reads as before.
///
/// Previous / Next Chapter has its own switch, on unless turned off, and gives way where the bar
/// has no room for everything (`ReaderBarButtons`, decision 145).
struct ReaderBarPreference: DynamicProperty {
    /// Whether Go Back / Go Forward excludes the other two buttons. False on every device
    /// (decision 132); the rule is kept so it can come back, for an iPhone only with
    /// `UIDevice.current.userInterfaceIdiom != .pad`.
    static var limitsCombinations: Bool { false }

    enum Controls: String {
        case headphones, autoTurn, both, skipButtons, neither

        func includes(_ option: Controls) -> Bool {
            self == option || (self == .both && (option == .headphones || option == .autoTurn))
        }

        func setting(_ option: Controls, enabled: Bool) -> Controls {
            guard includes(option) != enabled else { return self }
            if option == .skipButtons { return enabled ? .skipButtons : .neither }
            let other: Controls = option == .headphones ? .autoTurn : .headphones
            if includes(other) { return enabled ? .both : other }
            return enabled ? option : .neither
        }
    }

    @AppStorage("readerBarControls") private var selection: Controls?
    @AppStorage("readerShowsHeadphones") private var legacyHeadphones = true
    @AppStorage("readerShowsSkipButtons") private var legacySkipButtons = false
    /// Go Back / Go Forward shown beside the other two, while the rule is lifted.
    @AppStorage("readerBarSkipButtonsAlongside") private var skipButtonsAlongside = false
    @AppStorage("readerBarChapterButtons") private var chapterButtons = true
    /// The optional buttons in the order they were turned on, their names joined by commas.
    @AppStorage("readerBarTurnedOnOrder") private var turnedOnOrder = ""

    var controls: Controls {
        selection ?? (legacySkipButtons ? .skipButtons : (legacyHeadphones ? .headphones : .neither))
    }

    /// Whether the bar shows `option`'s button (`.headphones`, `.autoTurn` or `.skipButtons`).
    func shows(_ option: Controls) -> Bool {
        if option == .skipButtons && !Self.limitsCombinations {
            return controls == .skipButtons || skipButtonsAlongside
        }
        return controls.includes(option)
    }

    /// The buttons that are on. One turned on before the order was kept counts as earlier than
    /// any in it.
    var buttons: ReaderBarButtons {
        let order = turnedOnOrder.split(separator: ",").compactMap { Controls(rawValue: String($0)) }
        let on = ReaderBarButtons.allOptions.filter(shows)
        return ReaderBarButtons(
            options: on.filter { !order.contains($0) } + order.filter(on.contains), chapterButtons: chapterButtons)
    }

    /// `option`'s switch, for a bar `barWidth` points wide.
    func toggle(_ option: Controls, barWidth: CGFloat) -> Binding<Bool> {
        Binding(get: { shows(option) }, set: { enabled in
            guard !Self.limitsCombinations else {
                selection = controls.setting(option, enabled: enabled)
                return
            }
            var next = buttons
            next.set(option, enabled: enabled, barWidth: barWidth)
            store(next)
        })
    }

    /// Previous / Next Chapter's switch: on while a bar `barWidth` points wide shows them.
    func chapterToggle(barWidth: CGFloat) -> Binding<Bool> {
        Binding(get: { buttons.showsChapterButtons(barWidth: barWidth) }, set: { enabled in
            var next = buttons
            next.setChapterButtons(enabled: enabled, barWidth: barWidth)
            store(next)
        })
    }

    /// Another switch may move with the one tapped: it slides as that one does.
    private func store(_ next: ReaderBarButtons) {
        withAnimation {
            // A choice of the skip buttons alone, made under the rule, moves to their own switch.
            selection = next.options.filter { $0 != .skipButtons }
                .reduce(Controls.neither) { $0.setting($1, enabled: true) }
            skipButtonsAlongside = next.options.contains(.skipButtons)
            turnedOnOrder = next.options.map(\.rawValue).joined(separator: ",")
            chapterButtons = next.chapterButtons
        }
    }
}

/// The bar's buttons as its switches leave them (decision 145, pure). Where the bar has no room
/// for all of them, the one turned on last wins: another button turned on turns Previous / Next
/// Chapter off, and Previous / Next Chapter turned back on turns off the buttons turned on last,
/// as many as it takes. Room is counted with Stop, which comes and goes with listening, so the
/// chapter buttons never do.
struct ReaderBarButtons: Equatable {
    typealias Option = ReaderBarPreference.Controls

    static let allOptions: [Option] = [.headphones, .autoTurn, .skipButtons]

    /// The optional buttons that are on, the one turned on last at the end.
    private(set) var options: [Option]
    /// Previous / Next Chapter's own choice. A bar too narrow for it (the device turned, an iPad
    /// window made smaller) hides them without changing it (`showsChapterButtons`).
    private(set) var chapterButtons: Bool

    init(options: [Option], chapterButtons: Bool = true) {
        self.options = options
        self.chapterButtons = chapterButtons
    }

    /// The most items the capsule holds: these, Play/Pause and Stop.
    var mostCapsuleItems: Int {
        2 + options.reduce(0) { $0 + ($1 == .skipButtons ? 2 : 1) }
    }

    func showsChapterButtons(barWidth: CGFloat) -> Bool {
        chapterButtons && CapsuleLayout.fitsChapterButtons(barWidth: barWidth, items: mostCapsuleItems)
    }

    mutating func set(_ option: Option, enabled: Bool, barWidth: CGFloat) {
        options.removeAll { $0 == option }
        guard enabled else { return }
        options.append(option)
        chapterButtons = showsChapterButtons(barWidth: barWidth)
    }

    mutating func setChapterButtons(enabled: Bool, barWidth: CGFloat) {
        chapterButtons = enabled
        while enabled, !showsChapterButtons(barWidth: barWidth), !options.isEmpty { options.removeLast() }
    }
}

/// The reader's bottom bar (design.md §1.2–§1.4, §1.9, §1.13–§1.15): ‹ previous chapter |
/// ▶︎ ■ 🎧 in a glass capsule | next chapter ›, Stop (■, decision 68) only while a book's
/// listening is the active listening progress, this book's or another's (decision 91), which
/// Play/Pause and Stop then act on: the optional skip buttons flank these controls in place of headphones, with items
/// shrinking on narrow widths so the glass shapes never merge (`CapsuleLayout`). The chapter
/// buttons have a switch of their own and go where there is no room (decision 145). Stop's coming
/// and going animates the capsule's width; Play/Pause's own symbol changes at once. After a
/// Stop, VoiceOver's focus moves to Play. A custom glass bar, not the system's bottom
/// toolbar, because its center turns into the chapter scrubber: holding the capsule for
/// 100 ms, or dragging sideways on it straight away, stretches its glass into a full-width
/// track and pushes the chapter buttons off the screen (the owner's push, not a fade), and
/// the finger slides on without lifting (requests-4 decision 28, `ScrubGesture`). Swiping
/// up on the capsule pulls the player's panel out of it under the finger instead: its glass
/// grows into the panel and pushes the chapter buttons off the screen as the track does
/// (decision 82, `PlayerPull`, `PlayerPullPanel`).
/// This is the one exception to PLAN §10's "glass comes only from standard components"; it
/// uses `Glass.regular` only. Its sizes are its own design, the same on every device.
///
/// Its whole band takes touches, from 8 points above the bar to the screen's bottom edge,
/// so a slightly missed tap never turns a page or toggles the bars. The icons keep their
/// size whatever Dynamic Type says, as system bar items do; the chapter buttons show the Large
/// Content Viewer at accessibility sizes. With VoiceOver on, the hold is off and the capsule holds an
/// adjustable "Position in Chapter" item instead. It owns the scrubber's three haptics.
struct ReaderBottomBar: View {
    let reader: ReaderModel
    /// The swipe up's pull (decision 82): the bar writes the finger, draws its push and hides
    /// its capsule while the panel shows.
    let pull: PlayerPull
    /// Whether a swipe up pulls the player with the finger: not where the sheet shows full
    /// height (iPhone landscape) or as a form sheet (regular width), where it opens the
    /// player as Now Playing does.
    let canPullPlayer: Bool
    /// The capsule is under a sheet (an iPad's, which floats across it): it goes, glass and
    /// all, and takes no touch; the chapter buttons, beside the sheet, stay.
    let hidesCapsule: Bool
    var practicingSwipe = false
    /// Opens the full player, compact over the text (the reader presents it, requests-10
    /// decision 65), out of the capsule as it stands (`PlayerPullSource`; nil where the
    /// capsule holds more than its symbols, with VoiceOver).
    let showsPlayer: (PlayerPullSource?) -> Void
    /// A swipe up began: the reader begins the pull from the capsule as it stands, the
    /// panel's top at `top` (decision 82).
    let pullsPlayer: (_ source: PlayerPullSource, _ top: CGFloat) -> Void
    /// The swipe up's finger lifted moving this many points a second (positive down), or the
    /// touch was canceled (0): the reader settles the pull.
    let letsPullGo: (CGFloat) -> Void
    /// The capsule as it stands, as it changes: what the player closes back into (decision
    /// 82); nil where it holds more than its symbols, with VoiceOver.
    var capsuleChanged: (PlayerPullSource?) -> Void = { _ in }

    var capsuleMeasured: (CGRect) -> Void = { _ in }
    var didNavigate: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn
    @Environment(\.layoutDirection) private var layoutDirection
    private var barPreference = ReaderBarPreference()
    private var showsHeadphones: Bool { barPreference.shows(.headphones) }
    private var showsAutoTurn: Bool { barPreference.shows(.autoTurn) }
    private var wideControls: Bool { showsSkipButtons || (showsHeadphones && showsAutoTurn) }
    private var showsSkipButtons: Bool { barPreference.shows(.skipButtons) }
    private var showsChapterButtons: Bool { barPreference.buttons.showsChapterButtons(barWidth: barFrame.width) }

    @Namespace private var glass
    /// A finger is on the capsule (from touch-down; reset on lift and on cancellation).
    @GestureState private var isTouching = false
    /// The touch on the capsule: a tap, a hold or a drag.
    @State private var press = ScrubGesture()
    /// The hold's 100 ms clock for the touch under way.
    @State private var holdTimer: Task<Void, Never>?
    /// A hold or a drag opened the scrubber: the center buttons' actions do nothing until
    /// 300 ms after the lift.
    @State private var didHold = false
    @State private var holdRelease: Task<Void, Never>?
    /// The full-width bar on screen.
    @State private var barFrame = CGRect.zero
    /// Position in Chapter's width in the capsule while VoiceOver shows it, as last laid out.
    @State private var positionWidth: CGFloat = 0
    /// A swipe up pulls the player (decision 82): the bar's top when it began, where the
    /// panel's top starts, and the speed of the lift.
    @State private var isPulling = false
    @State private var pullOrigin: CGFloat = 0
    @State private var releaseVelocity: CGFloat = 0
    @State private var pullVelocity = PullVelocity()
    /// VoiceOver's focus goes to Play after a Stop.
    @AccessibilityFocusState private var isPlayFocused: Bool

    /// The bar's design sizes: every touch target at least 44 points, the chapter buttons'
    /// circles and the capsule equally tall. The margin is the most there is at the sides
    /// (many buttons narrow it, `sideMargin`) and below (`bottomPadding`).
    static let sideMargin: CGFloat = 28
    static let circleSize: CGFloat = 48
    /// Between the bar and what stands on the line just above it: the playback notice's
    /// card, and 回到朗读位置's band (its capsule drawn 5 points past it).
    static let gapAbove: CGFloat = 8
    /// Each of the capsule's buttons at full width (`CapsuleLayout` narrows them).
    static let capsuleItem = CGSize(width: 53, height: circleSize)
    /// The line inside the stretched track starts this far from its ends.
    static let lineInset: CGFloat = 20
    /// The chapter buttons go this far beyond the screen's edge while scrubbing.
    static let pushGap: CGFloat = 8

    /// From the screen's bottom edge to the bar's: as far as from its sides where the bottom
    /// safe area is at least that deep, else the safe area, and never less than the page's
    /// own least space there.
    static func bottomPadding(safeArea: CGFloat) -> CGFloat {
        max(min(safeArea, sideMargin), PageGeometry.minimumBottomPadding)
    }

    private static let hapticsLogger = Logger(subsystem: "com.chriszhong.NovelHere", category: "Haptics")

    var body: some View {
        let scrubbing = reader.isScrubbing
        GlassContainer(spacing: 8) {
            ZStack {
                Group {
                    previousChapter
                        .frame(maxWidth: .infinity, alignment: .leading)
                    nextChapter
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                // Only as a switch changes: a bar found too narrow at its first layout has none.
                .animation(.smooth(duration: 0.3), value: barPreference.buttons)
                center
            }
        }
        .padding(.horizontal, sideMargin)
        .frame(maxWidth: .infinity)
        // The outer bar, not the morphing center: a change of the bar's width (rotation, a
        // split view) ends the scrub, the morph itself never does.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            if reader.isScrubbing, abs(frame.width - barFrame.width) > 0.5 { reader.endScrub() }
            if barFrame == .zero { reader.bottomBarShown() }
            barFrame = frame
        }
        .background { band }
        .sensoryFeedback(trigger: reader.scrubFeedback) { old, new in Self.haptic(from: old, to: new) }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.4, bounce: 0.15), value: scrubbing)
    }

    // MARK: - Chapter buttons

    /// The margin the bar is drawn with.
    private var sideMargin: CGFloat {
        guard wideControls else { return Self.sideMargin }
        return CapsuleLayout.sideMargin(
            barWidth: barFrame.width, items: barPreference.buttons.mostCapsuleItems, showsChapterButtons: showsChapterButtons)
    }

    private var previousChapter: some View {
        chapterButton("Previous Chapter", systemImage: "chevron.backward", towardLeading: true) {
            reader.goToChapter(reader.chapterIndex - 1)
        }
        .disabled(!hasPreviousChapter)
    }

    private var nextChapter: some View {
        chapterButton("Next Chapter", systemImage: "chevron.forward", towardLeading: false) {
            reader.goToChapter(reader.chapterIndex + 1)
        }
        .disabled(!hasNextChapter)
    }

    private var hasPreviousChapter: Bool { isReading && reader.chapterIndex > 0 }
    private var hasNextChapter: Bool { isReading && reader.chapterIndex + 1 < reader.chapterCount }

    /// A glass circle pushed out past its edge of the screen while scrubbing, on the same
    /// spring as the morph; under Reduce Motion it dissolves in place instead.
    @ViewBuilder
    private func chapterButton(
        _ title: LocalizedStringKey, systemImage: String, towardLeading: Bool, action: @escaping () -> Void
    ) -> some View {
        let scrubbing = reader.isScrubbing
        if showsChapterButtons && !(scrubbing && reduceMotion) {
            let push = sideMargin + Self.circleSize + Self.pushGap
            Button(title, systemImage: systemImage, action: action)
                .labelStyle(.iconOnly)
                .font(Self.iconFont)
                .frame(width: Self.circleSize, height: Self.circleSize)
                .contentShape(.circle)
                .buttonStyle(.plain)
                .glassOrMaterial(in: .circle, interactive: true)
                .glassMaterializes()
                .dynamicTypeSize(.large)
                .accessibilityShowsLargeContentViewer()
                .modifier(ChapterPush(
                    push: towardLeading ? -push : push, isScrubbing: scrubbing, reduceMotion: reduceMotion,
                    top: pull.top ?? 0, geometry: pull.top == nil ? nil : pull.geometry))
                .allowsHitTesting(!scrubbing && !pull.isActive)
                .accessibilityHidden(scrubbing)
        }
    }

    // MARK: - Center

    /// The capsule, or the stretched track: one glass shape stretching between them
    /// (`stretchingCenter`); under Reduce Motion two shapes that dissolve (two glass IDs). The
    /// container stays across the change, so the hold's gesture keeps tracking.
    private var center: some View {
        ZStack {
            if !reduceMotion {
                stretchingCenter
            } else if reader.isScrubbing {
                track(maxWidth: .infinity)
                    .glassOrMaterial(in: .capsule)
                    .glassID("track", in: glass, matchedGeometry: false)
            } else {
                capsuleItems
                    .glassOrMaterial(in: .capsule, interactive: true, hidden: capsuleIsHidden)
                    .glassID("center", in: glass, matchedGeometry: false)
                    .animation(.easeInOut(duration: 0.2), value: showsStop)
            }
        }
        // The gap between the two icons takes the hold too, enabled or not.
        .contentShape(.capsule)
        .simultaneousGesture(hold, including: isVoiceOverOn ? .subviews : .all)
        .allowsHitTesting(!hidesCapsule)
        .accessibilityHidden(hidesCapsule)
        // It goes as the sheet comes, and comes back as the sheet goes.
        .animation(.readerBars, value: hidesCapsule)
        .onChange(of: isTouching) { _, touching in
            if !touching { touchEnded() }
        }
        // The bars went mid-touch: no clock may open a scrubber afterward.
        .onDisappear { touchEnded() }
        .onChange(of: isVoiceOverOn ? nil : capsuleSource, initial: true) { _, source in
            capsuleChanged(source)
        }
    }

    /// One glass shape whose width follows what it holds, on the bar's spring: the capsule's
    /// buttons shrink, blur and fade into its middle as it stretches into the track, and grow
    /// back out of it as it closes, the track fading out. The system's morph between two glass
    /// shapes shrank them toward the capsule's leading end, off its middle once Go Back /
    /// Go Forward joined it (owner, 2026-12-21: "let's change it to shrink to the center").
    private var stretchingCenter: some View {
        let scrubbing = reader.isScrubbing
        // Both stay, each centered in the glass, so neither rides its leading edge as it
        // stretches (a view inserted or removed would): the track grows out of the middle,
        // the buttons shrink into it where they stand. Their actions are off from the hold on
        // (`didHold`).
        return ZStack {
            track(maxWidth: scrubbing ? .infinity : 0)
                // The dot and the line up to it come with the scrub at their full length:
                // kept inside the growing track.
                .clipShape(.capsule)
                .opacity(scrubbing ? 1 : 0)
            capsuleItems
                .modifier(ShrinkIntoCenter(progress: scrubbing ? 1 : 0))
                .allowsHitTesting(!scrubbing)
                .accessibilityHidden(scrubbing)
        }
        .glassOrMaterial(in: .capsule, interactive: !scrubbing, hidden: !scrubbing && capsuleIsHidden)
        .glassID("center", in: glass, matchedGeometry: true)
        // Stop's coming and going: the glass's width animates with the items it holds, so its
        // edges and the items move in one motion.
        .animation(.smooth(duration: 0.3), value: showsStop)
    }

    private func track(maxWidth: CGFloat) -> some View {
        ScrubTrackView(reader: reader)
            .frame(maxWidth: maxWidth)
            .frame(height: Self.capsuleItem.height)
    }

    /// While the pull's panel shows it is the capsule's glass and draws its icons
    /// (`PlayerPullPanel`); under an iPad's sheet nothing is drawn.
    private var capsuleIsHidden: Bool { pull.isActive || hidesCapsule }

    private var capsuleItems: some View {
        capsule
            // The surrounding gesture still takes drags. A short practice swipe
            // must not accidentally start playback or clear listening progress.
            .allowsHitTesting(!practicingSwipe)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { capsuleMeasured($0) }
            .opacity(capsuleIsHidden ? 0 : 1)
    }

    /// Play/Pause, Stop (while a book's listening is the active progress), Position in Chapter
    /// (with VoiceOver), Now Playing. Stop's insertion and the capsule's width animate
    /// (`center`); Play/Pause's symbol does not (`PlayPauseSymbol`): only its position moves.
    private var capsule: some View {
        let showsStop = self.showsStop
        let width = itemWidth
        let other = reader.otherListenedTitle
        return HStack(spacing: 0) {
            if showsSkipButtons { skipButton(.backward, width: width) }
            playPause(width: width, other: other)
            if showsStop {
                Button("Stop Listening", systemImage: "stop.fill") { stopTapped() }
                    .modifier(CapsuleItem(width: width))
                    .accessibilityHint(stopHint(other: other))
                    .disabled(!isReading)
                    .transition(stopTransition)
            }
            if showsSkipButtons { skipButton(.forward, width: width) }
            if isVoiceOverOn && !wideControls { positionInChapter }
            if showsAutoTurn {
                Button {
                    if !didHold { reader.toggleAutoTurn() }
                } label: {
                    AutoTurnLabel(running: reader.autoTurning)
                }
                .modifier(CapsuleItem(width: width))
                .disabled(!reader.autoTurning && !reader.canStartAutoTurn)
            }
            if showsHeadphones {
                Button("Now Playing", systemImage: "headphones") {
                    guard !didHold else { return }
                    showsPlayer(isVoiceOverOn ? nil : capsuleSource)
                }
                .disabled(!isReading)
                .modifier(CapsuleItem(width: width))
            }
        }
    }

    /// One button whose title and symbol follow the play state, so inside the capsule's
    /// animation only its position moves (the owner: "the play button still flips between a
    /// triangle and a pause icon"). Pause while any book is read aloud (decision 91) or a play
    /// waits for its chapter (`ReaderModel.offersPause`); acting
    /// on another book, VoiceOver names it (`other`).
    private var goStep: SkipStep { reader.app.settings.steps.goStep(.buttons) }

    private func skipSymbol(_ direction: SeekDirection) -> String {
        reader.app.settings.stepButtonStyle.symbol(direction, step: goStep)
    }

    private func skipButton(_ direction: SeekDirection, width: CGFloat) -> some View {
        let title = direction == .backward
            ? String(localized: "Go Back \(goStep.distance)")
            : String(localized: "Go Forward \(goStep.distance)")
        return Button(title, systemImage: skipSymbol(direction)) {
            if !didHold { skip(direction) }
        }
        .modifier(CapsuleItem(width: width))
        .disabled(!isReading)
    }

    private func skip(_ direction: SeekDirection) {
        guard isReading else { return }
        Task {
            try? await reader.app.services.coordinator.navigate(
                direction == .backward ? .goBack : .goForward, from: .buttons)
        }
    }

    @ViewBuilder
    private func playPause(width: CGFloat, other: String?) -> some View {
        let isPlaying = reader.offersPause
        let button = Button {
            togglePlayback()
        } label: {
            Label {
                Text(isPlaying ? LocalizedStringKey("Pause") : LocalizedStringKey("Play"))
            } icon: {
                PlayPauseSymbol(isPlaying: isPlaying)
            }
        }
        .disabled(!isPlaying && !isReading)
        .modifier(CapsuleItem(width: width))
        .accessibilityHint(playHint(isPlaying: isPlaying, other: other))
        .accessibilityFocused($isPlayFocused)
        .accessibilityActions {
            if !showsHeadphones && isVoiceOverOn {
                Button("Now Playing") { showsPlayer(nil) }
            }
            if !showsChapterButtons {
                if hasPreviousChapter { Button("Previous Chapter") { reader.goToChapter(reader.chapterIndex - 1) } }
                if hasNextChapter { Button("Next Chapter") { reader.goToChapter(reader.chapterIndex + 1) } }
            }
        }

        // Share Play's target with the adjustable position when all four buttons are needed.
        if isVoiceOverOn && wideControls, let span = reader.chapterSpan {
            button
                .accessibilityValue(span.accessibilityValue ?? "")
                .accessibilityAdjustableAction(adjustPosition)
        } else {
            button
        }
    }

    /// Names the other book Play or Pause acts on (decision 91); none for this book's.
    private func playHint(isPlaying: Bool, other: String?) -> Text {
        guard let other else { return Text(verbatim: "") }
        return isPlaying
            ? Text("Pauses “\(other)”.", comment: "Reader bar: VoiceOver hint of Pause when another book than the one shown is read aloud (decision 91); the book's title.")
            : Text("Continues “\(other)”.", comment: "Reader bar: VoiceOver hint of Play when it resumes another book's listening, the active one (decision 91); the book's title.")
    }

    /// What Stop clears: this book's listening position, or the other book's (decision 91).
    private func stopHint(other: String?) -> Text {
        guard let other else { return Text("Clears this book's listening position.") }
        return Text(
            "Stops “\(other)” and clears its listening position.",
            comment: "Reader bar: VoiceOver hint of Stop when it stops another book than the one shown, the active listening (decision 91); the book's title.")
    }

    /// Stop shows while a book's listening is the active progress (decisions 68, 91), or a
    /// play waits for its chapter (`ListeningProgress`); hidden otherwise.
    private var showsStop: Bool { reader.hasListeningProgress }

    /// Each capsule item's width for the bar's width now (`CapsuleLayout`).
    private var itemWidth: CGFloat {
        // With VoiceOver, Position in Chapter takes its room in the capsule too.
        let extra = isVoiceOverOn && !wideControls && reader.chapterSpan != nil ? positionWidth : 0
        let count = 1 + (showsStop ? 1 : 0)
            + (showsSkipButtons ? 2 : 0) + (showsHeadphones ? 1 : 0) + (showsAutoTurn ? 1 : 0)
        return CapsuleLayout.itemWidth(
            barWidth: barFrame.width, items: count, extra: extra, showsChapterButtons: showsChapterButtons)
    }

    /// Stop fades in (and scales, unless Reduce Motion is on) in its own place, between Play
    /// and Now Playing as they part. The items are laid out from the capsule's leading edge,
    /// which moves out as the capsule widens: a Stop coming or going would ride along with it,
    /// across Now Playing, so its transition offsets it back by as much (`CapsuleLayout.edgeShift`).
    private var stopTransition: AnyTransition {
        let shift = barFrame.width > 0
            ? CapsuleLayout.edgeShift(barWidth: barFrame.width, showsHeadphones: showsHeadphones, showsSkipButtons: showsSkipButtons,
                                      showsAutoTurn: showsAutoTurn, showsChapterButtons: showsChapterButtons)
            : Self.capsuleItem.width / 2
        let appearance: AnyTransition = reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.6))
        return appearance.combined(with: .offset(x: -shift))
    }

    private func togglePlayback() {
        guard !didHold else { return }
        Task { await reader.playOrPause() }
    }

    /// The reader's Stop (decision 68): no confirmation; VoiceOver's focus then goes to Play.
    private func stopTapped() {
        guard !didHold else { return }
        Task {
            await reader.stopListening()
            isPlayFocused = true
        }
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
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { positionWidth = $0 }
                .accessibilityElement()
                .accessibilityLabel(Text("Position in Chapter"))
                .accessibilityValue(span.accessibilityValue ?? "")
                .accessibilityAdjustableAction(adjustPosition)
        }
    }

    private func adjustPosition(_ direction: AccessibilityAdjustmentDirection) {
        switch direction {
        case .increment: reader.adjustChapterPosition(forward: true)
        case .decrement: reader.adjustChapterPosition(forward: false)
        @unknown default: break
        }
    }

    // MARK: - The hold

    /// Every touch on the capsule, from touch-down (`ScrubGesture` tells a tap, a hold and a
    /// drag apart), simultaneous with the buttons, so a tap stays theirs. A hold or a drag
    /// replaces the buttons with the track, which cancels their press.
    private var hold: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($isTouching) { _, touching, _ in touching = true }
            .onChanged { value in
                if press.phase == .idle { pullVelocity = PullVelocity() }
                pullVelocity.add(y: value.location.y, at: value.time.timeIntervalSinceReferenceDate)
                perform(press.changed(to: value.location, from: value.startLocation, at: value.time.timeIntervalSinceReferenceDate))
            }
            .onEnded { value in
                let time = value.time.timeIntervalSinceReferenceDate
                touchEnded(at: time, velocity: pullVelocity.velocity(liftedAt: value.location.y, time: time))
            }
    }

    private func perform(_ actions: [ScrubGesture.Action]) {
        for action in actions {
            switch action {
            case .startHoldTimer(let touch):
                holdTimer?.cancel()
                holdTimer = Task {
                    try? await Task.sleep(for: ScrubGesture.holdDuration)
                    guard !Task.isCancelled else { return }
                    perform(press.holdElapsed(touch: touch))
                }
            case .begin(let x):
                scrubBegan(atX: x)
            case .move(let x):
                reader.scrubMoved(toX: x)
                if practicingSwipe, reader.isScrubbing, abs(x - press.start.x) >= ScrubGesture.slop {
                    didNavigate()
                }
            case .end:
                scrubEnded()
            case .tap(let x):
                tapped(atX: x)
            case .pullBegin(let dy):
                pullBegan(dy: dy)
            case .pullMove(let dy):
                guard isPulling else { break }
                pull.move(to: pullOrigin + dy)
            case .pullEnd(let lifted):
                pullEnded(lifted: lifted)
            }
        }
    }

    /// A firm tap that the hold had already turned into the scrubber (`ScrubGesture.tapGrace`):
    /// the button the touch went down on acts, as its own tap would have (`CapsuleHit`: the
    /// capsule sits in the bar's middle, its items from the leading side).
    private func tapped(atX x: CGFloat) {
        // The pull's panel covers the capsule until the sheet takes its place.
        guard !practicingSwipe, !pull.isActive else { return }
        let hit = CapsuleHit.item(
            atX: x, midX: barFrame.midX, showsStop: showsStop, showsHeadphones: showsHeadphones,
            showsSkipButtons: showsSkipButtons, showsAutoTurn: showsAutoTurn, itemWidth: itemWidth,
            rightToLeft: layoutDirection == .rightToLeft)
        switch hit {
        case .back: skip(.backward)
        case .forward: skip(.forward)
        case .playPause:
            guard reader.offersPause || isReading else { return }
            Task { await reader.playOrPause() }
        case .stop:
            guard isReading else { return }
            Task {
                await reader.stopListening()
                isPlayFocused = true
            }
        case .autoTurn: reader.toggleAutoTurn()
        case .nowPlaying:
            guard isReading else { return }
            showsPlayer(capsuleSource)
        }
    }

    /// A hold or a drag: the buttons' taps are off until after the lift, and the scrubber
    /// opens if it can (nothing opens, and no haptic plays, while the text isn't at rest).
    private func scrubBegan(atX x: CGFloat) {
        guard !pull.isActive else { return }
        didHold = true
        holdRelease?.cancel()
        let bar = ScrubBar(
            minX: barFrame.minX, maxX: barFrame.maxX,
            track: max(barFrame.width - 2 * (sideMargin + Self.lineInset), 1),
            rightToLeft: layoutDirection == .rightToLeft)
        _ = reader.beginScrub(atX: x, bar: bar)
    }

    /// The finger lifted at `time` (`onEnded`), moving `velocity` points a second down, or
    /// the system canceled the touch (SwiftUI calls no `onEnded` then; the gesture state
    /// resets either way). Idempotent.
    private func touchEnded(at time: TimeInterval? = nil, velocity: CGFloat = 0) {
        holdTimer?.cancel()
        holdTimer = nil
        releaseVelocity = velocity
        perform(press.ended(at: time))
    }

    // MARK: - The swipe up (decision 82)

    /// A swipe up began `dy` points from the touch-down: the panel comes out of the capsule,
    /// its top following the finger from the capsule's. Not while the book isn't open for
    /// reading (Now Playing is off then), nor while a pull let go is still settling. The
    /// buttons' taps are off until after the lift.
    private func pullBegan(dy: CGFloat) {
        guard isReading, !pull.isActive else { return }
        didHold = true
        holdRelease?.cancel()
        guard canPullPlayer else {
            showsPlayer(nil)
            return
        }
        pullOrigin = barFrame.minY
        isPulling = true
        pullsPlayer(capsuleSource, pullOrigin + dy)
    }

    /// The capsule as it stands on screen, its symbols and each one's width (the panel draws
    /// them over its glass as they fade out; leading to trailing, the panel's row follows the
    /// layout direction, as the capsule's).
    private var capsuleSource: PlayerPullSource {
        let width = itemWidth
        var symbols: [PlayerPullSource.Symbol] = [.system(reader.offersPause ? "pause.fill" : "play.fill")]
        if showsStop { symbols.append(.system("stop.fill")) }
        if showsSkipButtons {
            symbols.insert(.system(skipSymbol(.backward)), at: 0)
            symbols.append(.system(skipSymbol(.forward)))
        }
        if showsAutoTurn { symbols.append(.autoTurn(running: reader.autoTurning)) }
        if showsHeadphones { symbols.append(.system("headphones")) }
        let capsuleWidth = width * CGFloat(symbols.count)
        let capsule = CGRect(
            x: barFrame.midX - capsuleWidth / 2, y: barFrame.minY, width: capsuleWidth, height: Self.capsuleItem.height)
        return PlayerPullSource(frame: capsule, symbols: symbols, itemWidth: width)
    }

    /// The finger lifted (or the touch was canceled): the panel settles.
    private func pullEnded(lifted: Bool) {
        guard isPulling else {
            releaseTaps()
            return
        }
        isPulling = false
        letsPullGo(lifted ? releaseVelocity : 0)
        releaseTaps()
    }

    private func scrubEnded() {
        reader.endScrub()
        releaseTaps()
    }

    /// The buttons' taps come back 300 ms after a hold's, a drag's or a pull's lift.
    private func releaseTaps() {
        holdRelease?.cancel()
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

    /// The scrubber's haptics (design.md §4.1 H1–H3): a light impact when a hold or a drag
    /// opens it (also when a drag's first move stepped in the same event), a selection tick
    /// per page (thinned to one per 40 ms by the session), a rigid impact on arriving at the
    /// chapter's real start or end. Nothing on release.
    private static func haptic(from old: ScrubFeedback, to new: ScrubFeedback) -> SensoryFeedback? {
        let kind = ScrubFeedback.kindToPlay(from: old, to: new)
        #if DEBUG
        hapticsLogger.debug("Haptics: \(String(describing: kind), privacy: .public)")
        #endif
        switch kind {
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

/// One of the capsule's buttons: an icon at the system bar's size, which Dynamic Type
/// leaves alone, `width` wide (`CapsuleLayout`). No Large Content Viewer here (design.md §1.2's fallback, decided on the
/// simulator at AX5): its own long press took the capsule's hold, so the scrubber never
/// opened and the viewer followed the finger instead; with the 100 ms hold (requests-4
/// decision 28) the viewer could not open before the scrubber anyway. At large sizes
/// play/pause and Now Playing stay reachable through the full player and VoiceOver; the
/// chapter buttons keep their viewer.
private struct CapsuleItem: ViewModifier {
    var width = ReaderBottomBar.capsuleItem.width

    func body(content: Content) -> some View {
        content
            .labelStyle(.iconOnly)
            .font(ReaderBottomBar.iconFont)
            .frame(width: width, height: ReaderBottomBar.capsuleItem.height)
            .contentShape(Rectangle())
            .buttonStyle(.plain)
            .dynamicTypeSize(.large)
    }
}

/// The capsule's buttons going into the stretching glass's middle (`progress` 1): smaller,
/// blurred and fading, about their own center, the capsule's and the bar's middle.
private struct ShrinkIntoCenter: ViewModifier {
    var progress: CGFloat

    func body(content: Content) -> some View {
        content
            .scaleEffect(1 - 0.7 * progress, anchor: .center)
            .blur(radius: 6 * progress)
            .opacity(1 - progress)
    }
}

/// The capsule's Play/Pause symbol: both glyphs always there, the one not shown at no
/// opacity, switched with no animation (`animation(nil) { … }` scopes that to the opacity
/// alone), so a play state that changes inside the capsule's Stop animation swaps at once
/// while the symbol's position still moves with the capsule. A label whose symbol name
/// changed inside that animation cross-faded the two glyphs, even with
/// `contentTransition(.identity)` (seen on iOS 27).
private struct PlayPauseSymbol: View {
    let isPlaying: Bool

    var body: some View {
        ZStack {
            Image(systemName: "play.fill")
                .animation(nil) { $0.opacity(isPlaying ? 0 : 1) }
            Image(systemName: "pause.fill")
                .animation(nil) { $0.opacity(isPlaying ? 1 : 0) }
        }
    }
}

/// The capsule's items' width (decision 68, C21): 53 points each, narrowed on narrow bars so
/// 12 points stay between the capsule and each chapter circle (the glass container merges
/// shapes closer than 8), never under 44. Without the chapter buttons their room is the
/// capsule's. `extra`: the room another item takes in the capsule (Position in Chapter, with
/// VoiceOver). Pure.
enum CapsuleLayout {
    static let gapToCircles: CGFloat = 12
    static let minimumWidth: CGFloat = 44

    /// What a chapter button takes at each side of the capsule.
    private static func circleRoom(_ showsChapterButtons: Bool) -> CGFloat {
        showsChapterButtons ? ReaderBottomBar.circleSize + gapToCircles : 0
    }

    /// What is left at each side of the bar with `items` at their narrowest; negative where they
    /// don't fit.
    private static func leastMargin(barWidth: CGFloat, items: Int, showsChapterButtons: Bool) -> CGFloat {
        (barWidth - CGFloat(items) * minimumWidth) / 2 - circleRoom(showsChapterButtons)
    }

    /// Whether the chapter buttons fit beside a capsule of `items`, clear of it and on the screen
    /// (true until the bar is laid out).
    static func fitsChapterButtons(barWidth: CGFloat, items: Int) -> Bool {
        barWidth <= 0 || leastMargin(barWidth: barWidth, items: items, showsChapterButtons: true) >= 0
    }

    /// The bar's side margin: narrowed where `items` at 44 points need the room.
    static func sideMargin(barWidth: CGFloat, items: Int, showsChapterButtons: Bool) -> CGFloat {
        guard barWidth > 0 else { return ReaderBottomBar.sideMargin }
        return min(
            ReaderBottomBar.sideMargin,
            max(0, leastMargin(barWidth: barWidth, items: items, showsChapterButtons: showsChapterButtons)))
    }

    static func itemWidth(barWidth: CGFloat, items: Int, extra: CGFloat = 0, showsChapterButtons: Bool = true) -> CGFloat {
        // A lone Play button uses the same diameter as the bar's height, including
        // during the first layout and in the player pull's source frame.
        if items == 1 { return ReaderBottomBar.capsuleItem.height }
        guard barWidth > 0 else { return ReaderBottomBar.capsuleItem.width }
        let room = barWidth - 2 * ReaderBottomBar.sideMargin - 2 * circleRoom(showsChapterButtons) - extra
        return min(ReaderBottomBar.capsuleItem.width, max(minimumWidth, room / CGFloat(max(items, 1))))
    }

    /// How far each end of the centered capsule moves when Stop comes or goes: half the width
    /// it adds (Stop, and the other items narrowing on a narrow bar).
    static func edgeShift(barWidth: CGFloat, showsHeadphones: Bool = true, showsSkipButtons: Bool = false,
                          showsAutoTurn: Bool = false, showsChapterButtons: Bool = true) -> CGFloat {
        func width(_ count: Int) -> CGFloat {
            CGFloat(count) * itemWidth(barWidth: barWidth, items: count, showsChapterButtons: showsChapterButtons)
        }
        let count = 1 + (showsSkipButtons ? 2 : 0) + (showsHeadphones ? 1 : 0) + (showsAutoTurn ? 1 : 0)
        return (width(count + 1) - width(count)) / 2
    }
}

/// Which capsule button a firm tap that the hold turned into the scrubber lands on (pure).
/// Skip buttons flank playback; Auto Page Turn and Now Playing can trail them.
enum CapsuleHit: Equatable {
    case back, playPause, stop, forward, autoTurn, nowPlaying

    static func item(
        atX x: CGFloat, midX: CGFloat, showsStop: Bool, showsHeadphones: Bool = true,
        showsSkipButtons: Bool = false, showsAutoTurn: Bool = false, itemWidth: CGFloat, rightToLeft: Bool
    ) -> CapsuleHit {
        var items: [CapsuleHit] = showsSkipButtons ? [.back, .playPause] : [.playPause]
        if showsStop { items.append(.stop) }
        if showsSkipButtons { items.append(.forward) }
        if showsAutoTurn { items.append(.autoTurn) }
        if showsHeadphones { items.append(.nowPlaying) }
        let width = itemWidth * CGFloat(items.count)
        let fromLeading = rightToLeft ? (midX + width / 2) - x : x - (midX - width / 2)
        let index = Int((fromLeading / max(itemWidth, 1)).rounded(.down))
        return items[min(max(index, 0), items.count - 1)]
    }
}

/// A chapter button's place: out past the screen's edge (`push`, signed) while scrubbing; as
/// far as the pull's panel has widened while it shows, read from the panel's top as it is
/// drawn, so the buttons keep to its edges through a release's animation too. Under Reduce
/// Motion they stay and fade instead.
@Animatable
private struct ChapterPush: ViewModifier {
    let push: CGFloat
    let isScrubbing: Bool
    let reduceMotion: Bool
    var top: CGFloat
    let geometry: PlayerPullGeometry?

    func body(content: Content) -> some View {
        let widening = geometry?.widening(top: top) ?? 0
        content
            .offset(x: reduceMotion ? 0 : push * (isScrubbing ? 1 : widening))
            .opacity(reduceMotion ? 1 - widening : 1)
    }
}
