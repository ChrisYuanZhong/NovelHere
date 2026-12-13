import Listening
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import Observation
import OSLog
import SwiftUI

/// The speed popover of the full player (design.md §2.2 as design-2 §1.10–1.11 adapted
/// it): "Playback Speed", the voice whose speed it is (requests-6 decision 49), the value,
/// a slider from the tortoise to the hare with a detent at 1×, Normal Speed and the
/// footnotes; no −/+ buttons (the owner: "keep it simple", requests-4 decision 30). The
/// speed is a synthesis setting: nothing is previewed, and a value is applied once per
/// intent through the editor's `CommitPump` (on release, which restarts the current
/// sentence at the new speed, decision 50; 0.8 s after the last VoiceOver step; at once for
/// Normal Speed; flushed when the popover closes, then `onClose`).
struct PlayerSpeedPopover: View {
    /// The popover's width below the accessibility text sizes (the sleep timer's too).
    static let width: CGFloat = 300

    let editor: PlayerSpeedEditor
    /// After the popover is gone and its pending value committed (the clear question).
    var onClose: () -> Void = {}
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// H4 (design.md §4.1): a light impact when a drag snaps into the 1× detent. Off if the
    /// device check finds the iOS 27 slider already plays one at its neutral value or tick.
    static let playsDetentHaptic = true

    var body: some View {
        let display = PlayerSpeedDisplay(
            support: editor.support(during: model.playing.speed), state: model.playing.state,
            cloudCannotPlay: Self.cloudCannotPlay(model))
        let range = display.range
        let shown = editor.pump.shown
        // At accessibility sizes it is a sheet (`PlayerSpeedButton`) as wide as the screen,
        // it scrolls when it is taller than its room, and the slider loses the tortoise and
        // the hare, so its track keeps a usable length (review: 54 points at AX5 in a
        // 300-point popover, whose title and slider were cut off).
        let isLarge = dynamicTypeSize.isAccessibilitySize

        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 2) {
                    Text("Playback Speed")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    // The voice whose speed this is: names as the user wrote them.
                    Text(verbatim: Self.voiceName(editor.voice, model: model))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

                Text(verbatim: PlayerFormat.rate(shown))
                    .font(.title2.monospacedDigit())
                    .frame(minWidth: 88)
                    // The slider says the value; this is its visible twin.
                    .accessibilityHidden(true)

                // No ticks and no `step:` (check VP1, iOS 27): a slider given `ticks:` keeps its
                // value on them (`SliderTick(1.0)` alone held the thumb at 1×), and `step: 0.05`
                // draws a mark for each of the 31 steps whatever the `tick` closure returns. The
                // grid comes from the binding (`PlayerSpeedStep`), and 1× is marked by the fill,
                // which grows from it (`neutralValue`), and the detent.
                NeutralSlider(
                    value: Binding(get: { display.sliderValue(shown) }, set: { editor.drag($0, in: range) }),
                    range: range,
                    neutralValue: range.contains(1) ? 1 : nil,
                    label: { Text("Playback Speed") },
                    minimumValueLabel: {
                        if !isLarge { Image(systemName: "tortoise.fill").accessibilityHidden(true) }
                    },
                    maximumValueLabel: {
                        if !isLarge { Image(systemName: "hare.fill").accessibilityHidden(true) }
                    },
                    onEditingChanged: { editing in
                        if editing { editor.beginDrag() } else { editor.endDrag() }
                    }
                )
                .disabled(display.isFixed)
                .accessibilityValue(Text(verbatim: PlayerFormat.spokenRate(display.isFixed ? 1 : shown)))
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: editor.step(up: true, in: range)
                    case .decrement: editor.step(up: false, in: range)
                    @unknown default: break
                    }
                }

                Button {
                    editor.normal()
                } label: {
                    Text("Normal Speed")
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(.bordered)
                .disabled(shown == 1 || display.isFixed)

                if !display.footnotes.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(display.footnotes, id: \.self) { footnote in
                            Text(footnote.text)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(20)
            .frame(width: isLarge ? nil : Self.width)
        }
        .scrollBounceBehavior(.basedOnSize)
        .sensoryFeedback(.impact(weight: .light), trigger: editor.detentEntries) { _, _ in Self.playsDetentHaptic }
        .onDisappear {
            editor.pump.flush()
            onClose()
        }
    }

    /// The name of the voice whose speed the popover sets: the config's name, or the
    /// on-device voice's (its own name while it speaks, else "On-device voice").
    static func voiceName(_ voice: SpeedVoice?, model: AppModel) -> String {
        switch voice {
        case .cloud(let id)?:
            if let name = model.configs.first(where: { $0.id == id })?.name { return name }
        case .onDevice?:
            if case .onDevice(_, let name)? = model.playing.voice { return name }
            return String(localized: "On-device voice")
        case nil:
            break
        }
        if case .cloud(_, let voice)? = model.playing.voice { return voice }
        return ""
    }

    /// The cloud would play (a usable voice, consent) but can't now: offline, out of quota,
    /// unreachable, rate-limited past the wait (C8: the offline footnote shows only then).
    static func cloudCannotPlay(_ model: AppModel) -> Bool {
        guard model.canUseCloudVoice else { return false }
        let link = model.playing.link
        if case .unavailable(.onDeviceVoiceChosen) = link.outlook { return false }
        return !link.cloudCanPlay(hasConsent: true)
    }
}

/// What the popover shows for the voice whose speed it sets (design-2 §1.1, §1.10), pure:
/// the slider's range, where the thumb sits, and the footnotes.
struct PlayerSpeedDisplay: Equatable {
    enum Footnote: Hashable {
        /// A Fixed Speed voice is in use: "This voice always speaks at 1×."
        case fixedSpeed
        /// Playing: letting go restarts the current sentence at the new speed (requests-6
        /// decision 50).
        case restartsSentence
        /// The cloud can't play (C8): downloads and the short-term buffer play at the speed
        /// they were made.
        case offlineDownloads

        var text: LocalizedStringKey {
            switch self {
            case .fixedSpeed: "This voice always speaks at 1×."
            case .restartsSentence: "When you let go, the current sentence starts again at the new speed."
            case .offlineDownloads: "Offline, downloads and buffered audio play at the speed they were made."
            }
        }
    }

    /// The slider's range: the voice's own; the whole range for a Fixed Speed voice, whose
    /// slider is off at 1×.
    var range: ClosedRange<Double>
    /// A Fixed Speed voice (requests-6 decision 49: its own speed means nothing): the slider
    /// and Normal Speed are off and the thumb sits at 1×.
    var isFixed: Bool
    var footnotes: [Footnote]

    init(support: SpeedSupport, state: PlayState, cloudCannotPlay: Bool) {
        var footnotes: [Footnote] = []
        switch support {
        case .adjustable(let range):
            self.range = range
            isFixed = false
        case .fixed:
            range = PlaybackRate.range
            isFixed = true
            footnotes.append(.fixedSpeed)
        }
        if AppModel.isAudible(state), !isFixed { footnotes.append(.restartsSentence) }
        if cloudCannotPlay { footnotes.append(.offlineDownloads) }
        self.footnotes = footnotes
    }

    /// Where the thumb sits for the speed shown: the speed itself, within the range (a
    /// stored 2× on a voice that reaches 1.8× sits at the end and still reads 2×); 1× for
    /// a Fixed Speed voice.
    func sliderValue(_ shown: Double) -> Double {
        if isFixed { return PlaybackRate.normal }
        guard shown.isFinite else { return min(max(1, range.lowerBound), range.upperBound) }
        return min(max(shown, range.lowerBound), range.upperBound)
    }
}

/// The popover's state, owned by the speed button so the button's label follows a drag:
/// the commit pump, the detent haptic's trigger, and the session: the voice the popover
/// opened on (requests-6 decision 49: its commits set that voice's speed), its speed and
/// what it could make then, and every speed committed while it is open (decision 57).
@Observable
@MainActor
final class PlayerSpeedEditor {
    /// The momentum rule (C1, check VP1): nil while the iOS 27 slider stops changing the
    /// value at `onEditingChanged(false)`; 250 ms if it keeps moving after the release.
    static let releaseSettle: Duration? = nil

    let pump: CommitPump<Double>
    /// Counts drags into the 1× detent (H4's trigger).
    private(set) var detentEntries = 0
    /// The popover's opening under way; its `rateAtOpen` is nil while it is closed.
    @ObservationIgnored private let session: Session

    /// One opening of the popover.
    @MainActor
    final class Session {
        var voice: SpeedVoice?
        /// What `voice` could make when the popover opened (`SpeedSupport`).
        var support = SpeedSupport.full
        var rateAtOpen: Double?
        var openedAt = Date.distantPast
        /// Every speed committed while it is open.
        var tried: Set<Double> = []
    }

    /// One opening of the popover, as it closed.
    struct ClosedSession: Equatable {
        /// The voice it opened on, whose speed it set.
        var voice: SpeedVoice?
        var rateAtOpen: Double
        /// The speed committed when it closed.
        var committed: Double
        /// Every speed committed while it was open (the last one among them).
        var tried: Set<Double>
        var openedAt: Date
    }

    /// `commit` gets each value with the voice the popover opened on (nil before one opened).
    init(rate: Double, startTimer: @escaping CommitPump<Double>.StartTimer = SleepingCommitTimer.start,
         commit: @escaping (Double, SpeedVoice?) -> Void) {
        let session = Session()
        self.session = session
        pump = CommitPump(
            committed: rate, releaseSettle: Self.releaseSettle, label: "speed", startTimer: startTimer,
            commit: { value in
                if session.rateAtOpen != nil { session.tried.insert(value) }
                commit(value, session.voice)
            })
    }

    /// For a commit that needs no voice (On-Device Voices, tests).
    convenience init(rate: Double, startTimer: @escaping CommitPump<Double>.StartTimer = SleepingCommitTimer.start,
                     commit: @escaping (Double) -> Void) {
        self.init(rate: rate, startTimer: startTimer) { value, _ in commit(value) }
    }

    /// The voice the popover sets the speed of: the one current when it opened.
    var voice: SpeedVoice? { session.voice }

    /// The popover opens on `voice`, whose speed is `rate` and which makes `support`, at
    /// `date`.
    func opened(voice: SpeedVoice?, rate: Double, support: SpeedSupport, at date: Date = .now) {
        pump.adopt(rate)
        session.voice = voice
        session.support = support
        session.rateAtOpen = pump.committed
        session.openedAt = date
        session.tried = []
    }

    /// The popover closed: the session it ends. Nil when it was not open.
    func closed() -> ClosedSession? {
        guard let rateAtOpen = session.rateAtOpen else { return nil }
        session.rateAtOpen = nil
        return ClosedSession(
            voice: session.voice, rateAtOpen: rateAtOpen, committed: pump.committed, tried: session.tried,
            openedAt: session.openedAt)
    }

    /// The speeds changed elsewhere (Siri, the lock screen, a voice switch or a failover):
    /// the button shows the speed of the voice in use; while the popover is open, the speed
    /// of the voice it opened on, which its header names and its commits set, whatever voice
    /// plays now.
    func follow(_ speed: NowPlayingParts.Speed) {
        if session.rateAtOpen != nil, let voice = session.voice, voice != speed.voice {
            pump.adopt(speed.speeds.speed(of: voice))
        } else {
            pump.adopt(speed.rate)
        }
    }

    /// What the slider offers while `speed` is the voice in use: that voice's support (it
    /// follows an edit or a hand-off) while it is the voice the popover sets, or the popover
    /// is closed; once another voice plays (a failover, Siri), the support of the voice it
    /// opened on, as it was then, so a commit stays within that voice's range (an
    /// OpenAI-compatible voice's 0.25×–4× while an Azure voice plays, and the reverse).
    func support(during speed: NowPlayingParts.Speed) -> SpeedSupport {
        guard session.rateAtOpen != nil, let voice = session.voice, voice != speed.voice else { return speed.support }
        return session.support
    }

    func beginDrag() {
        pump.beginEditing()
    }

    /// The slider's value moved to `raw`: by the finger (snapped to the grid, sticky at
    /// 1×), or, outside a drag, by VoiceOver or the keyboard.
    func drag(_ raw: Double, in range: ClosedRange<Double>) {
        let current = pump.shown
        let next = PlayerSpeedStep.dragged(raw, from: current, in: range)
        if pump.isEditing {
            if next == 1, current != 1 {
                detentEntries += 1
                #if DEBUG
                    if PlayerSpeedPopover.playsDetentHaptic { SpeedLog.haptics.debug("Haptics: detent") }
                #endif
            }
        } else {
            #if DEBUG
                SpeedLog.speed.info("Speed: slider value changed outside a drag")
            #endif
        }
        guard next != current else { return }
        pump.change(next)
    }

    func endDrag() {
        pump.endEditing(pump.shown)
    }

    /// VoiceOver's adjustable action: one grid step, committed 0.8 s after the last.
    func step(up: Bool, in range: ClosedRange<Double>) {
        let next = PlayerSpeedStep.stepped(pump.shown, up: up, in: range)
        guard next != pump.shown else { return }
        pump.change(next)
    }

    /// Normal Speed: 1× at once.
    func normal() {
        pump.commitNow(PlaybackRate.normal)
    }
}

#if DEBUG
    enum SpeedLog {
        nonisolated static let speed = Logger(subsystem: "com.chriszhong.NovelHere", category: "Speed")
        nonisolated static let haptics = Logger(subsystem: "com.chriszhong.NovelHere", category: "Haptics")
    }
#endif
