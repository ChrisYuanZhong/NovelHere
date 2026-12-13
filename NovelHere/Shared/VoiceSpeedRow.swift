import ListeningContracts
import SwiftUI

/// A voice's own speed (requests-6 decision 49), as the voice editor and On-Device Voices
/// show it: "Speed" with the value ("1.35×") over a slider from the tortoise to the hare,
/// on the player's grid with its sticky 1× (`PlayerSpeedStep`); VoiceOver steps the grid.
/// A Fixed Speed voice reads "1× (this voice has a fixed speed)" and can't be moved.
struct VoiceSpeedRow: View {
    let shown: Double
    var isFixedSpeed = false
    /// The speeds the voice makes: 0.5–2, 0.25–4 for an OpenAI-compatible voice.
    var range: ClosedRange<Double> = PlaybackRate.range
    /// The slider's raw value, while dragged.
    let drag: @MainActor (Double) -> Void
    /// VoiceOver's adjustable action: one grid step up (true) or down.
    let step: @MainActor (Bool) -> Void
    /// A drag began (true) or ended.
    var editing: @MainActor (Bool) -> Void = { _ in }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let value = isFixedSpeed ? PlaybackRate.normal : shown
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent {
                if isFixedSpeed {
                    Text("1× (this voice has a fixed speed)")
                } else {
                    Text(verbatim: PlayerFormat.rate(value)).monospacedDigit()
                }
            } label: {
                Text("Speed")
            }
            .accessibilityHidden(true)
            NeutralSlider(
                value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) }, set: drag),
                range: range,
                neutralValue: PlaybackRate.normal,
                label: { Text("Speed") },
                minimumValueLabel: {
                    if !dynamicTypeSize.isAccessibilitySize { Image(systemName: "tortoise.fill").accessibilityHidden(true) }
                },
                maximumValueLabel: {
                    if !dynamicTypeSize.isAccessibilitySize { Image(systemName: "hare.fill").accessibilityHidden(true) }
                },
                onEditingChanged: editing
            )
            .disabled(isFixedSpeed)
            .accessibilityValue(isFixedSpeed
                ? Text("1× (this voice has a fixed speed)") : Text(verbatim: PlayerFormat.spokenRate(value)))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: step(true)
                case .decrement: step(false)
                @unknown default: break
                }
            }
        }
    }
}
