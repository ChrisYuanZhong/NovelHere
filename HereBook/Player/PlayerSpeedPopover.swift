import Listening
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import Observation
import OSLog
import SwiftUI

/// The speed popover of the full player (design.md §2.2 as design-2 §1.10–1.11 adapted
/// it): "Playback Speed", the value, a slider from the tortoise to the hare with a detent
/// at 1×, Normal Speed and the footnotes; no −/+ buttons (the owner: "keep it simple",
/// requests-4 decision 30). The speed is a synthesis setting: nothing is previewed, and a
/// value is applied once per intent through the editor's `CommitPump` (on release; 0.8 s
/// after the last VoiceOver step; at once for Normal Speed; flushed when the popover
/// closes).
struct PlayerSpeedPopover: View {
    let editor: PlayerSpeedEditor
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// H4 (design.md §4.1): a light impact when a drag snaps into the 1× detent. Off if the
    /// device check finds the iOS 27 slider already plays one at its neutral value or tick.
    static let playsDetentHaptic = true

    var body: some View {
        let display = PlayerSpeedDisplay(
            support: model.nowPlaying.speedSupport, state: model.nowPlaying.state,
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
                Text("Playback Speed")
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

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
                Slider(
                    value: Binding(get: { display.sliderValue(shown) }, set: { editor.drag($0, in: range) }),
                    in: range,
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
                .accessibilityValue(Text(verbatim: PlayerFormat.spokenRate(shown)))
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
                .disabled(shown == 1)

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
            .frame(width: isLarge ? nil : 300)
        }
        .scrollBounceBehavior(.basedOnSize)
        .sensoryFeedback(.impact(weight: .light), trigger: editor.detentEntries) { _, _ in Self.playsDetentHaptic }
        .onDisappear { editor.pump.flush() }
    }

    /// The cloud would play (a usable voice, consent) but can't now: offline, out of quota,
    /// unreachable, rate-limited past the wait (C8: the offline footnote shows only then).
    static func cloudCannotPlay(_ model: AppModel) -> Bool {
        guard model.canUseCloudVoice else { return false }
        let link = model.nowPlaying.link
        if case .unavailable(.onDeviceVoiceChosen) = link.outlook { return false }
        return !link.cloudCanPlay(hasConsent: true)
    }
}

/// What the popover shows for the voice in use (design-2 §1.1, §1.10), pure: the slider's
/// range, where the thumb sits, and the footnotes.
struct PlayerSpeedDisplay: Equatable {
    enum Footnote: Hashable {
        /// A Fixed Speed voice is in use: "This voice always speaks at 1×."
        case fixedSpeed
        /// Playing: the new speed starts after the current sentence (the lazy cut, §1.4).
        case startsAfterSentence
        /// The cloud can't play (C8): downloads play at the speed they were made.
        case offlineDownloads

        var text: LocalizedStringKey {
            switch self {
            case .fixedSpeed: "This voice always speaks at 1×."
            case .startsAfterSentence: "The new speed starts after the current sentence, once its audio arrives."
            case .offlineDownloads: "Offline, downloads play at the speed they were made."
            }
        }
    }

    /// The slider's range: the voice's own, or for a Fixed Speed voice the whole range (the
    /// stored speed stays adjustable: it is the speed of every other voice).
    var range: ClosedRange<Double>
    var footnotes: [Footnote]

    init(support: SpeedSupport, state: PlayState, cloudCannotPlay: Bool) {
        var footnotes: [Footnote] = []
        switch support {
        case .adjustable(let range):
            self.range = range
        case .fixed:
            range = PlaybackRate.range
            footnotes.append(.fixedSpeed)
        }
        if AppModel.isAudible(state) { footnotes.append(.startsAfterSentence) }
        if cloudCannotPlay { footnotes.append(.offlineDownloads) }
        self.footnotes = footnotes
    }

    /// Where the thumb sits for the speed shown: the speed itself, within the range (a
    /// stored 2× on a voice that reaches 1.8× sits at the end and still reads 2×).
    func sliderValue(_ shown: Double) -> Double {
        guard shown.isFinite else { return min(max(1, range.lowerBound), range.upperBound) }
        return min(max(shown, range.lowerBound), range.upperBound)
    }
}

/// The popover's state, owned by the speed button so the button's label follows a drag:
/// the commit pump and the detent haptic's trigger.
@Observable
@MainActor
final class PlayerSpeedEditor {
    /// The momentum rule (C1, check VP1): nil while the iOS 27 slider stops changing the
    /// value at `onEditingChanged(false)`; 250 ms if it keeps moving after the release.
    static let releaseSettle: Duration? = nil

    let pump: CommitPump<Double>
    /// Counts drags into the 1× detent (H4's trigger).
    private(set) var detentEntries = 0

    init(rate: Double, startTimer: @escaping CommitPump<Double>.StartTimer = SleepingCommitTimer.start,
         commit: @escaping (Double) -> Void) {
        pump = CommitPump(
            committed: rate, releaseSettle: Self.releaseSettle, label: "speed", startTimer: startTimer, commit: commit)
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
        nonisolated static let speed = Logger(subsystem: "com.chrisyuanzhong.HereBook", category: "Speed")
        nonisolated static let haptics = Logger(subsystem: "com.chrisyuanzhong.HereBook", category: "Haptics")
    }
#endif
