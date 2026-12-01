import Listening
import Storage
import SwiftUI
import TTSPlanning

/// 跳转步长 (PLAN 8): how far 后退 / 前进 and 大步后退 / 大步前进 move (N × 秒 / 分钟 / 句 / 段 / 字),
/// and what Previous / Next does (the lock screen, Control Center, CarPlay, headphones and
/// the car's buttons, decision 59): the three rows of PLAN 8's step table, each saved as part
/// of `ListeningSettings.steps` through the facade. Siri's "Go Back" (`NavigateIntent`) uses
/// these steps; no number is ever spoken.
struct StepSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var pending = PendingChanges()

    var body: some View {
        let steps = pending.setting(ListeningSettings.steps, in: model) { $0.steps }
        Form {
            Section {
                stepRows(steps.skip)
            } header: {
                Text("Go Back / Go Forward")
            } footer: {
                Text("Siri uses this step for Go Back and Go Forward.")
            }
            Section {
                stepRows(steps.bigSkip)
            } header: {
                Text("Big Step Back / Big Step Forward")
            } footer: {
                Text("Siri uses these steps when you say “Audiobook go back” or “Audiobook big step forward”, so you never say a number.")
            }
            Section {
                Picker("Moves By", selection: steps.track) {
                    Text("Sentence").tag(TrackStep.sentence)
                    Text("Paragraph").tag(TrackStep.paragraph)
                    Text("Chapter").tag(TrackStep.chapter)
                    Text("Go Back / Go Forward Step").tag(TrackStep.skipStep)
                }
            } header: {
                Text("Previous / Next", comment: "Section header: what the previous and next buttons of the lock screen, Control Center, CarPlay, headphones and the car do (PLAN 8, decision 59).")
            } footer: {
                Text("The previous and next buttons on the lock screen, in Control Center and CarPlay, on headphones and in the car move by this.")
            }
        }
        .navigationTitle("Skip Steps")
        .saveFailureAlert($pending.failure)
    }

    /// The amount and its unit. Each unit keeps its own amount (design-2 §3): switching
    /// from 30 seconds to Sentences shows the sentences' own amount (1, or 10 for Big Step),
    /// and switching back shows 30 seconds again. The stepper moves 5 seconds, 10
    /// characters, or 1 of anything else.
    @ViewBuilder
    private func stepRows(_ step: Binding<SkipStep>) -> some View {
        StepperRow(
            title: Text("Amount"), value: step.amount, in: SkipStep.amountRange,
            step: step.wrappedValue.unit.stepperStep, shown: step.wrappedValue.amount.formatted())
        Picker("Unit", selection: step.unit) {
            Text("Seconds").tag(SkipUnit.second)
            Text("Minutes").tag(SkipUnit.minute)
            Text("Sentences").tag(SkipUnit.sentence)
            Text("Paragraphs").tag(SkipUnit.paragraph)
            Text("Characters").tag(SkipUnit.character)
        }
    }
}
