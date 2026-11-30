import Listening
import Storage
import SwiftUI
import TTSPlanning

/// 跳转步长 (PLAN 8): how far 后退 / 前进 and 大步后退 / 大步前进 move (N × 秒 / 分钟 / 句 / 段 / 字),
/// and what headphone and steering-wheel next / previous do: the three rows of PLAN 8's step
/// table, each saved as part of `ListeningSettings.steps` through the facade. Siri's "Go
/// Back" (`NavigateIntent`) and the lock screen's skip buttons use these steps; no number is
/// ever spoken.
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
                Text("The lock screen's skip buttons use this step when it is in seconds or minutes, and 15 seconds otherwise.")
            }
            Section {
                stepRows(steps.bigSkip)
            } header: {
                Text("Big Step Back / Big Step Forward")
            } footer: {
                Text("Siri uses these steps when you say “Audiobook go back” or “Audiobook big step forward”, so you never say a number.")
            }
            Section("Headphone Previous / Next") {
                Picker("Moves By", selection: steps.track) {
                    Text("Sentence").tag(TrackStep.sentence)
                    Text("Paragraph").tag(TrackStep.paragraph)
                    Text("Chapter").tag(TrackStep.chapter)
                    Text("Go Back / Go Forward Step").tag(TrackStep.skipStep)
                }
            }
        }
        .navigationTitle("Skip Steps")
        .saveFailureAlert($pending.failure)
    }

    @ViewBuilder
    private func stepRows(_ step: Binding<SkipStep>) -> some View {
        StepperRow(
            title: Text("Amount"), value: step.amount, in: SkipStep.amountRange, step: 1,
            shown: step.wrappedValue.amount.formatted())
        Picker("Unit", selection: unitBinding(step)) {
            Text("Seconds").tag(SkipUnit.second)
            Text("Minutes").tag(SkipUnit.minute)
            Text("Sentences").tag(SkipUnit.sentence)
            Text("Paragraphs").tag(SkipUnit.paragraph)
            Text("Characters").tag(SkipUnit.character)
        }
    }

    /// The unit, which on a change also sets the amount to that unit's own default, so
    /// 30 seconds don't become 30 sentences.
    private func unitBinding(_ step: Binding<SkipStep>) -> Binding<SkipUnit> {
        Binding {
            step.wrappedValue.unit
        } set: { unit in
            guard unit != step.wrappedValue.unit else { return }
            step.wrappedValue = SkipStep(amount: Self.defaultAmount(for: unit), unit: unit)
        }
    }

    /// The amount a unit starts at when it is picked: 30 seconds, one of anything else.
    static func defaultAmount(for unit: SkipUnit) -> Int {
        switch unit {
        case .second: 30
        default: 1
        }
    }
}
