import SwiftUI

/// A stepper for one number of the reader's appearance with its value beside its name, so
/// the figure is seen while the page changes; VoiceOver reads the same figure as the value
/// and adjusts it with swipes up and down. At accessibility text sizes the name has a line
/// of its own above the figure and the stepper (`StepperRow`), so it is not broken inside
/// its words.
///
/// Steps land on whole multiples of `step`, counted in steps and divided back (7 / 10 is
/// 0.7, where 7 × 0.1 is 0.7000000000000001), so the value stored is the value shown.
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
                let stepped = (newValue / step).rounded() / (1 / step)
                value = min(max(stepped, range.lowerBound), range.upperBound)
            })
    }
}
