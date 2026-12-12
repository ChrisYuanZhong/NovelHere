import SwiftUI
import TTSPlanning

/// The Download sheet's Listening Time (design-3 §3.2): the value in large type, a slider
/// from 0.5 h to the top with no `step:` (so iOS draws no ticks), the typed hours, and Rest
/// of Book.
struct DownloadDurationSection: View {
    @Bindable var model: DownloadSheetModel
    var isFieldFocused: FocusState<Bool>.Binding

    var body: some View {
        Section {
            Text(valueLabel)
                .font(.title2.monospacedDigit())
                .accessibilityLabel(Text("Listening Time", comment: "Download sheet: the section of the listening time to download (design-3 §3.1)."))
                .accessibilityValue(Text(valueLabelForVoiceOver))
            if let upper = model.sliderUpper {
                Slider(
                    value: Binding(get: { model.sliderValue }, set: { model.slide(to: $0) }),
                    in: DownloadRange.sliderMinimumHours...upper
                ) {
                    Text("Listening Time", comment: "Download sheet: the section of the listening time to download (design-3 §3.1).")
                } minimumValueLabel: {
                    Text(DownloadText.duration(DownloadRange.sliderMinimumHours * 3600))
                        .accessibilityLabel(Text(DownloadText.duration(DownloadRange.sliderMinimumHours * 3600, wide: true)))
                } maximumValueLabel: {
                    Text(DownloadText.duration(upper * 3600))
                        .accessibilityLabel(Text(DownloadText.duration(upper * 3600, wide: true)))
                }
                .accessibilityValue(Text(DownloadText.duration(model.sliderValue * 3600, wide: true)))
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: model.slide(to: model.sliderValue + DownloadRange.sliderStepHours)
                    case .decrement: model.slide(to: model.sliderValue - DownloadRange.sliderStepHours)
                    @unknown default: break
                    }
                }
            }
            // The field takes the rest of the row, so the whole row's right side focuses it.
            HStack {
                Text("Hours", comment: "Download sheet: the field for a typed number of hours, with no upper limit (design-3 §3.2).")
                    .accessibilityHidden(true)
                TextField(
                    text: $model.hoursText,
                    prompt: Text(verbatim: DownloadText.hoursNumber(DownloadSheetModel.firstHours))
                ) {
                    Text("Hours", comment: "Download sheet: the field for a typed number of hours, with no upper limit (design-3 §3.2).")
                }
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .focused(isFieldFocused)
                .monospacedDigit()
            }
            Button {
                isFieldFocused.wrappedValue = false
                model.chooseRestOfBook()
            } label: {
                LabeledContent {
                    Text(DownloadText.duration(model.restOfBookSeconds))
                        .monospacedDigit()
                } label: {
                    Text(DownloadText.restOfBookLabel())
                }
            }
            .accessibilityValue(Text(DownloadText.duration(model.restOfBookSeconds, wide: true)))
        } header: {
            Text("Listening Time", comment: "Download sheet: the section of the listening time to download (design-3 §3.1).")
        } footer: {
            Text(footer)
        }
    }

    /// "15 hr", the typed value; "Rest of Book" when it reaches the end; a dash while the
    /// text is not a number.
    private var valueLabel: String {
        guard let hours = model.typedHours else { return "–" }
        if model.reachesEndOfBook { return DownloadText.restOfBookLabel() }
        return DownloadText.duration(hours * 3600)
    }

    private var valueLabelForVoiceOver: String {
        guard let hours = model.typedHours else { return DownloadText.enterHours() }
        if model.reachesEndOfBook { return DownloadText.restOfBookLabel() }
        return DownloadText.duration(hours * 3600, wide: true)
    }

    private var footer: String {
        guard model.typedHours != nil else { return DownloadText.enterHours() }
        if model.reachesEndOfBook {
            return DownloadText.sentences([DownloadText.restOfBook(model.restOfBookSeconds), DownloadText.stopsAtEnd()])
        }
        return DownloadText.restOfBook(model.restOfBookSeconds)
    }
}
