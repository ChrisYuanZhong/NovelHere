import SwiftUI

/// A stepper with its name and its value: on one row, the value beside the name; at
/// accessibility text sizes the name on a line of its own and the value and the stepper
/// below it, as one row leaves the name about 100 points and breaks it inside its words
/// ("Para / grap / h"). VoiceOver reads the name, the value, and adjusts it with swipes up
/// and down, either way.
struct StepperRow<Value: Strideable>: View {
    let title: Text
    @Binding var value: Value
    let range: ClosedRange<Value>
    let step: Value.Stride
    /// The value as the row shows it ("19", "45%").
    let shown: String
    /// The value as VoiceOver says it, when the row abbreviates it ("2 seconds" for "2 s");
    /// nil: `shown`.
    let spoken: String?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(
        title: Text, value: Binding<Value>, in range: ClosedRange<Value>, step: Value.Stride, shown: String,
        spoken: String? = nil
    ) {
        self.title = title
        _value = value
        self.range = range
        self.step = step
        self.shown = shown
        self.spoken = spoken
    }

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading) {
                // VoiceOver hears the name with the stepper.
                title
                    .accessibilityHidden(true)
                stepper { figure }
            }
        } else {
            stepper {
                LabeledContent {
                    figure
                } label: {
                    title
                }
            }
        }
    }

    private func stepper(@ViewBuilder label: () -> some View) -> some View {
        Stepper(value: $value, in: range, step: step, label: label)
            .accessibilityLabel(title)
            .accessibilityValue(Text(verbatim: spoken ?? shown))
    }

    private var figure: some View {
        Text(verbatim: shown)
            .monospacedDigit()
            .foregroundStyle(.secondary)
    }
}
