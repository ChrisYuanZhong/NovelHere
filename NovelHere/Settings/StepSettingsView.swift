import Listening
import Storage
import SwiftUI
import TTSPlanning

/// 跳转步长 (PLAN 8, requests-9): how far each move goes, as summary rows that open one
/// step's editor (`StepEditorView`), like the Podcasts app's Skip Buttons.
///
/// - Buttons: the full player's go-back and go-forward buttons (a tap goes back or forward,
///   a touch and hold offers Jump), and Previous / Next everywhere else (the lock screen,
///   Control Center, CarPlay, headphones, the car's buttons, decision 59), which always
///   moves like Go Back / Go Forward. Button Style (requests-10 decision 66) picks how the
///   player draws the pair, arrows (the default) or circular arrows, on a page of its own
///   whose options show their symbols as the player would.
/// - Siri Only: what "Audiobook Go Back" and "Audiobook Jump Back" move by
///   (`NavigateIntent`), so no number is ever spoken. The Siri Shortcuts page opens the same
///   two editors.
///
/// The page reads `model.settings`; the step editors write the steps and Button Style's page
/// writes the style.
struct StepSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let steps = model.settings.steps
        Form {
            Section {
                StepSummaryRow(slot: .buttonsGo, steps: steps)
                StepSummaryRow(slot: .buttonsJump, steps: steps)
                buttonStyleRow
            } header: {
                Text("Buttons", comment: "Skip Steps section header: the steps of the player's Go Back / Go Forward buttons and of Previous / Next (requests-9).")
            } footer: {
                Text("The player's Go Back and Go Forward buttons use these; touch and hold one to jump. Previous and Next on the lock screen, in Control Center and CarPlay, on headphones and in the car move like Go Back and Go Forward. Button Style sets how Go Back and Go Forward look in the player.", comment: "Skip Steps, footer of the Buttons section (requests-9; the last sentence, on Button Style, requests-10).")
            }
            Section {
                StepSummaryRow(slot: .siriGo, steps: steps)
                StepSummaryRow(slot: .siriJump, steps: steps)
            } header: {
                Text("Siri Only", comment: "Skip Steps section header: Siri's own steps, used by Siri and the Shortcuts app only (requests-9).")
            } footer: {
                Text("When you say “Audiobook Go Back” or “Audiobook Jump Forward”, Siri moves this far, so you never say a number. The same actions in the Shortcuts app do too.", comment: "Skip Steps, footer of the Siri Only section. The phrases are registered App Shortcut phrases (听书后退, 听书跳过).")
            }
            ShortSentencesSection()
        }
        .readableWidth()
        .navigationTitle("Skip Steps")
    }

    /// Button Style: a summary row, like the step rows, that opens its picker.
    private var buttonStyleRow: some View {
        NavigationLink {
            StepButtonStyleView()
        } label: {
            LabeledContent {
                Text(model.settings.stepButtonStyle.title)
            } label: {
                StepButtonStyleView.title
            }
        }
    }
}

/// Button Style's page (requests-10 decision 66): the two styles, each with the pair of
/// symbols the player draws in it for the buttons' Go Back / Go Forward step set now; the
/// one in use checked. Saved through the facade, as the step editors save theirs.
struct StepButtonStyleView: View {
    @Environment(AppModel.self) private var model
    @State private var pending = PendingChanges()

    static let title = Text(
        "Button Style",
        comment: "Skip Steps → Buttons: the row and page that pick how the player's Go Back and Go Forward buttons look, arrows or circular arrows (requests-10).")

    var body: some View {
        let go = model.settings.steps.goStep(.buttons)
        let selection = pending.setting(ListeningSettings.stepButtonStyle, in: model) { $0.stepButtonStyle }
        Form {
            Picker(selection: selection) {
                ForEach(StepButtonStyle.allCases, id: \.self) { style in
                    Label {
                        Text(style.title)
                    } icon: {
                        HStack(spacing: 6) {
                            Image(systemName: style.symbol(.backward, step: go))
                            Image(systemName: style.symbol(.forward, step: go))
                        }
                        .foregroundStyle(.primary)
                        .accessibilityHidden(true)
                    }
                    .labelStyle(StyleOptionLabelStyle())
                    // Before the row's spacer: the name takes the room the checkmark leaves
                    // rather than half of it, so it stays whole at the larger text sizes.
                    .layoutPriority(1)
                    .tag(style)
                }
            } label: {
                Self.title
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        .readableWidth()
        .navigationTitle(Self.title)
        .navigationBarTitleDisplayMode(.inline)
        .saveFailureAlert($pending.failure)
    }
}

/// An option's symbols in a column of their own before its name, so the two names line up;
/// at the accessibility text sizes, above its name, which then has the row's whole width and
/// stays whole.
private struct StyleOptionLabelStyle: LabelStyle {
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 64
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func makeBody(configuration: Configuration) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                configuration.icon
                configuration.title
            }
        } else {
            HStack(spacing: 12) {
                configuration.icon
                    .frame(minWidth: iconWidth, alignment: .leading)
                configuration.title
            }
        }
    }
}

/// A step's name and distance ("Go Back / Go Forward  30 seconds ›"), opening its editor.
/// VoiceOver reads it as one element: "Go Back and Go Forward, 30 seconds, button".
struct StepSummaryRow: View {
    let slot: StepSlot
    let steps: StepSettings
    /// The row's name; the pair's name unless a page says otherwise (Siri's Step).
    var title: LocalizedStringResource?
    var spokenTitle: LocalizedStringResource?
    /// The row's text size: a settings row's, or a page's smaller sub-item size. Set on the
    /// texts themselves, since a navigation link's label in a list does not take the font of
    /// the views around it.
    var font: Font = .body

    var body: some View {
        let distance = steps[keyPath: slot.keyPath].distance
        NavigationLink {
            StepEditorView(slot: slot)
        } label: {
            LabeledContent {
                Text(distance).font(font)
            } label: {
                Text(title ?? slot.title).font(font)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(spokenTitle ?? slot.spokenTitle))
        .accessibilityValue(Text(distance))
    }
}

/// Short Sentences (decision 92): going back by sentence or paragraph, and Repeat Sentence,
/// skip sentences and paragraphs shorter than a number of seconds, up to a limit in a row
/// (`ShortUnitSkipping`); going forward skips nothing. Both are seconds at 1×.
private struct ShortSentencesSection: View {
    @Environment(AppModel.self) private var model
    @State private var pending = PendingChanges()

    var body: some View {
        let shorter = pending.setting(ListeningSettings.shortUnitSeconds, in: model) { $0.shortUnitSeconds }
        let limit = pending.setting(ListeningSettings.shortUnitLimitSeconds, in: model) { $0.shortUnitLimitSeconds }
        Section {
            StepperRow(
                title: Text("Shorter Than", comment: "Skip Steps → Short Sentences: going back, sentences and paragraphs shorter than this many seconds are skipped (decision 92)."),
                value: shorter, in: ShortUnitSkipping.shorterThanRange, step: ShortUnitSkipping.shorterThanStep,
                shown: shorter.wrappedValue > 0
                    ? Self.seconds(shorter.wrappedValue)
                    : String(localized: "Off"),
                spoken: shorter.wrappedValue > 0 ? Self.spokenSeconds(shorter.wrappedValue) : nil)
            if shorter.wrappedValue > 0 {
                StepperRow(
                    title: Text("At Most", comment: "Skip Steps → Short Sentences: how many seconds of short sentences in a row going back may skip (decision 92)."),
                    value: limit, in: ShortUnitSkipping.limitRange, step: ShortUnitSkipping.limitStep,
                    shown: Self.seconds(limit.wrappedValue), spoken: Self.spokenSeconds(limit.wrappedValue))
            }
        } header: {
            Text("Short Sentences", comment: "Skip Steps section header: going back by sentence or paragraph skips short ones (decision 92).")
        } footer: {
            Text("Going back a sentence or paragraph, or repeating a sentence, skips sentences and paragraphs shorter than this, up to At Most in a row. Going forward skips nothing. Times are at 1× speed.", comment: "Skip Steps, footer of the Short Sentences section (decision 92).")
        }
        .saveFailureAlert($pending.failure)
    }

    /// "2 s", "1.5 s".
    private static func seconds(_ value: Double) -> String {
        let number = value.formatted(.number.precision(.fractionLength(0...1)))
        return String(localized: "\(number) s", comment: "Skip Steps → Short Sentences: a number of seconds, abbreviated (秒).")
    }

    /// "2 seconds", "1.5 seconds": for VoiceOver, which would say the abbreviation's letter.
    private static func spokenSeconds(_ value: Double) -> String {
        Measurement(value: value, unit: UnitDuration.seconds)
            .formatted(.measurement(width: .wide, numberFormatStyle: .number.precision(.fractionLength(0...1))))
    }
}
