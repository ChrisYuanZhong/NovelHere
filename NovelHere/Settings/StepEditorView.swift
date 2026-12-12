import Listening
import Storage
import SwiftUI
import TTSPlanning

/// One of the four steps of 跳转步长 (requests-9): the buttons' and Siri's Go Back / Go
/// Forward and Jump Back / Jump Forward. Skip Steps lists all four; the Siri Shortcuts page
/// opens Siri's two from its Audiobook Move section. Both open the same `StepEditorView`.
enum StepSlot: Hashable, CaseIterable {
    case buttonsGo, buttonsJump, siriGo, siriJump

    /// Where the step is kept in `StepSettings`.
    var keyPath: WritableKeyPath<StepSettings, SkipStep> {
        switch self {
        case .buttonsGo: \.skip
        case .buttonsJump: \.bigSkip
        case .siriGo: \.siriSkip
        case .siriJump: \.siriBigSkip
        }
    }

    /// The pair's name: the row's title and the editor's.
    var title: LocalizedStringResource {
        switch self {
        case .buttonsGo, .siriGo: "Go Back / Go Forward"
        case .buttonsJump, .siriJump:
            LocalizedStringResource(
                "Jump Back / Jump Forward",
                comment: "Skip Steps: the row and editor of the bigger step (跳回 / 跳过; was Big Step Back / Big Step Forward, requests-9).")
        }
    }

    /// The pair's name as VoiceOver says it, with no slash.
    var spokenTitle: LocalizedStringResource {
        switch self {
        case .buttonsGo, .siriGo:
            LocalizedStringResource(
                "Go Back and Go Forward", comment: "VoiceOver label of the Go Back / Go Forward step row (no slash).")
        case .buttonsJump, .siriJump:
            LocalizedStringResource(
                "Jump Back and Jump Forward", comment: "VoiceOver label of the Jump Back / Jump Forward step row (no slash).")
        }
    }

    /// Who moves by this step, under the editor's amount, so the pushed page always says
    /// whether it is the buttons' step or Siri's.
    var footer: LocalizedStringResource {
        switch self {
        case .buttonsGo:
            LocalizedStringResource(
                "The player's Go Back and Go Forward buttons move this far, and so do Previous and Next on the lock screen, in Control Center and CarPlay, on headphones and in the car.",
                comment: "Step editor footer: the buttons' Go Back / Go Forward step (requests-9).")
        case .buttonsJump:
            LocalizedStringResource(
                "Touch and hold the player's Go Back or Go Forward button to jump this far.",
                comment: "Step editor footer: the buttons' Jump Back / Jump Forward step (the hold menu of the full player's buttons).")
        case .siriGo:
            LocalizedStringResource(
                "Only Siri uses this: “Audiobook Go Back” and “Audiobook Go Forward” move this far.",
                comment: "Step editor footer: Siri's Go Back / Go Forward step. The phrases are registered App Shortcut phrases (听书后退, 听书前进).")
        case .siriJump:
            LocalizedStringResource(
                "Only Siri uses this: “Audiobook Jump Back” and “Audiobook Jump Forward” move this far.",
                comment: "Step editor footer: Siri's Jump Back / Jump Forward step. The phrases are registered App Shortcut phrases (听书跳回, 听书跳过).")
        }
    }
}

/// One step: its amount, read as a distance ("30 seconds"), and its unit, all five listed
/// with a checkmark. Each unit keeps its own amount (design-2 §3): picking Sentences shows
/// the sentences' own amount, and picking Seconds again shows 30 seconds again. The stepper
/// moves 5 seconds, 10 characters or 1 of anything else, landing on whole multiples
/// (`SkipUnit.steppedAmount`). Saved as part of `ListeningSettings.steps` through the facade.
struct StepEditorView: View {
    let slot: StepSlot
    @Environment(AppModel.self) private var model
    @State private var pending = PendingChanges()

    var body: some View {
        let steps = pending.setting(ListeningSettings.steps, in: model) { $0.steps }
        let step = steps[dynamicMember: slot.keyPath]
        Form {
            Section {
                StepperRow(
                    title: Text("Amount"), value: amount(step), in: SkipStep.amountRange,
                    step: step.wrappedValue.unit.stepperStep, shown: step.wrappedValue.distance)
            } footer: {
                Text(slot.footer)
            }
            Section {
                Picker("Unit", selection: step.unit) {
                    Text("Seconds").tag(SkipUnit.second)
                    Text("Minutes").tag(SkipUnit.minute)
                    Text("Sentences").tag(SkipUnit.sentence)
                    Text("Paragraphs").tag(SkipUnit.paragraph)
                    Text("Characters").tag(SkipUnit.character)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("Unit")
            } footer: {
                Text("Each unit keeps its own amount.", comment: "Step editor, under the units: switching the unit shows that unit's own amount (design-2 §3).")
            }
        }
        .readableWidth()
        .navigationTitle(Text(slot.title))
        .navigationBarTitleDisplayMode(.inline)
        .saveFailureAlert($pending.failure)
    }

    /// The amount, each stepper tap landing on the unit's grid.
    private func amount(_ step: Binding<SkipStep>) -> Binding<Int> {
        Binding {
            step.wrappedValue.amount
        } set: { newValue in
            let old = step.wrappedValue.amount
            guard newValue != old else { return }
            step.wrappedValue.amount = step.wrappedValue.unit.steppedAmount(from: old, up: newValue > old)
        }
    }
}
