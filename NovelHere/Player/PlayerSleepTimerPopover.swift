import Listening
import ListeningCoordinator
import SwiftUI

/// The sleep timer popover of the full player: "Sleep Timer", the length, what runs now, a
/// plain slider of 5 to 60 minutes in steps of 5 (no end icons), Start Timer or Turn
/// Off, and End of Chapter.
///
/// The slider is the app's one sleep timer length (`SleepTimerLength`, 15 minutes until
/// changed), the one Settings → Siri Shortcuts shows: moving it here moves it there, and a
/// minutes timer set by Siri moves it too. Letting go of it starts the timer at that length
/// from now (or starts it again); Start Timer does the same without a drag. A VoiceOver step
/// changes a running minutes timer at once; while none runs it only sets the length.
struct PlayerSleepTimerPopover: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(SleepTimerLength.key) private var stored = SleepTimerLength.defaultMinutes
    @State private var isDragging = false
    /// Start Timer or Turn Off was pressed here: VoiceOver's focus goes to the one that
    /// takes its place.
    @State private var wasPressed = false
    @AccessibilityFocusState private var isTimerButtonFocused: Bool

    var body: some View {
        let status = model.playing.sleepTimer
        let minutes = self.minutes
        // At accessibility sizes it is a sheet as wide as the screen (`PlayerSleepTimerButton`).
        let isLarge = dynamicTypeSize.isAccessibilitySize

        ScrollView {
            VStack(spacing: 16) {
                Text("Sleep Timer")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)

                VStack(spacing: 2) {
                    Text(verbatim: PlayerFormat.minutes(minutes, width: .abbreviated))
                        .font(.title2.monospacedDigit())
                        // The slider says the value; this is its visible twin.
                        .accessibilityHidden(true)
                    statusLine(status)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

                Slider(value: sliderValue(status), in: Self.bounds, step: Double(SleepTimerLength.step)) {
                    Text("Sleep Timer Length")
                } onEditingChanged: { editing in
                    isDragging = editing
                    if !editing { start() }
                }
                .accessibilityValue(PlayerFormat.minutes(minutes))

                ViewThatFits {
                    HStack(spacing: 12) { buttons(status) }
                    VStack(spacing: 12) { buttons(status) }
                }
            }
            .padding(20)
            .frame(width: isLarge ? nil : PlayerSpeedPopover.width)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onChange(of: status == nil) {
            guard wasPressed else { return }
            wasPressed = false
            isTimerButtonFocused = true
        }
    }

    @ViewBuilder
    private func buttons(_ status: SleepTimerStatus?) -> some View {
        if status == nil {
            Button("Start Timer") {
                wasPressed = true
                start()
            }
            .buttonStyle(.borderedProminent)
            .accessibilityFocused($isTimerButtonFocused)
        } else {
            Button("Turn Off") {
                wasPressed = true
                set(nil)
            }
            .buttonStyle(.bordered)
            .accessibilityFocused($isTimerButtonFocused)
        }
        Button("End of Chapter") { set(.endOfChapter) }
            .buttonStyle(.bordered)
            .disabled(status?.setting == .endOfChapter || status?.setting == .chapters(1))
    }

    /// What runs now: the countdown, or while Count Only Listening Time holds it (decision
    /// 119) the listening time left, standing still; the chapter ends left, or Off.
    private func statusLine(_ status: SleepTimerStatus?) -> Text {
        if let clock = model.playing.sleepTimerClock {
            switch clock {
            case .counting:
                return Text("Stops in \(clock.text())")
            case .held:
                return Text(
                    "Stops after \(clock.text()) of listening",
                    comment: "Sleep timer popover while Count Only Listening Time holds a minutes timer (nothing heard, decision 119): the listening time left, such as “12:34”.")
            }
        }
        if let left = status?.chapterEndsLeft, left > 1 { return Text("\(left) chapters left") }
        if status != nil { return Text("Stops at the end of this chapter") }
        return Text(PlayerSleepTimerLabel.idle)
    }

    /// The slider's value, on the 5-minute grid. Outside a drag (VoiceOver, the keyboard) a
    /// change restarts a running minutes timer at once.
    private func sliderValue(_ status: SleepTimerStatus?) -> Binding<Double> {
        Binding {
            Double(minutes)
        } set: { newValue in
            let next = SleepTimerLength.normalized(newValue)
            guard next != minutes else { return }
            stored = next
            if !isDragging, case .minutes? = status?.setting { start() }
        }
    }

    /// The stored length, on the grid.
    private var minutes: Int {
        SleepTimerLength.normalized(Double(stored))
    }

    private func start() {
        set(.minutes(minutes))
    }

    private func set(_ setting: SleepTimerSetting?) {
        let coordinator = model.services.coordinator
        Task { await coordinator.setSleepTimer(setting) }
    }

    private static let bounds =
        Double(SleepTimerLength.range.lowerBound)...Double(SleepTimerLength.range.upperBound)
}
