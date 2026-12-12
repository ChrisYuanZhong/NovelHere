import SwiftUI

/// A stepper for one number of the reader's appearance with its value beside its name, so
/// the figure is seen while the page changes; VoiceOver reads the same figure as the value
/// and adjusts it with swipes up and down. At accessibility text sizes the name has a line
/// of its own above the figure and the stepper (`StepperRow`), so it is not broken inside
/// its words.
///
/// Steps land on whole multiples of `step`, counted in steps and divided back (7 / 10 is
/// 0.7, where 7 × 0.1 is 0.7000000000000001), so the value stored is the value shown. A
/// value between two multiples (Paragraph Spacing's 75% on a 10% step) moves to the next
/// multiple in the direction of the tap: 80% up, 70% down.
struct AppearanceStepper: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    /// The value as the row shows it ("19", "45%").
    let shown: (Double) -> String

    init(
        _ title: LocalizedStringKey, value: Binding<Double>, in range: ClosedRange<Double>, step: Double,
        shown: @escaping (Double) -> String
    ) {
        self.title = title
        _value = value
        self.range = range
        self.step = step
        self.shown = shown
    }

    var body: some View {
        StepperRow(title: Text(title), value: steppedValue, in: range, step: step, shown: shown(value))
    }

    private var steppedValue: Binding<Double> {
        Binding(
            get: { value },
            set: { newValue in
                value = Self.stepped(from: value, toward: newValue, step: step, in: range)
            })
    }

    /// One step from `value` toward `newValue` (what the stepper or VoiceOver asked for),
    /// landing on the next whole multiple of `step` that way, inside `range`.
    static func stepped(from value: Double, toward newValue: Double, step: Double, in range: ClosedRange<Double>)
        -> Double
    {
        guard newValue != value else { return value }
        let scale = 1 / step
        // A value on the grid counts as on it, whatever its last bit (0.7 / 0.1 is 6.999…).
        let steps = value * scale
        let target = newValue > value ? (steps + 1e-6).rounded(.down) + 1 : (steps - 1e-6).rounded(.up) - 1
        return min(max(target / scale, range.lowerBound), range.upperBound)
    }
}
