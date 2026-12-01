import Listening
import SwiftUI
import TTSPlanning

/// 跳转步长 (PLAN 8, requests-9): how far each move goes, as summary rows that open one
/// step's editor (`StepEditorView`), like the Podcasts app's Skip Buttons.
///
/// - Buttons: the full player's go-back and go-forward buttons (a tap goes back or forward,
///   a touch and hold offers Jump), and Previous / Next everywhere else (the lock screen,
///   Control Center, CarPlay, headphones, the car's buttons, decision 59), which always
///   moves like Go Back / Go Forward.
/// - Siri Only: what "Audiobook Go Back" and "Audiobook Jump Back" move by
///   (`NavigateIntent`), so no number is ever spoken. The Siri Shortcuts page opens the same
///   two editors.
///
/// The page only reads `model.settings.steps`; the editors write.
struct StepSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let steps = model.settings.steps
        Form {
            Section {
                StepSummaryRow(slot: .buttonsGo, steps: steps)
                StepSummaryRow(slot: .buttonsJump, steps: steps)
            } header: {
                Text("Buttons", comment: "Skip Steps section header: the steps of the player's Go Back / Go Forward buttons and of Previous / Next (requests-9).")
            } footer: {
                Text("The player’s Go Back and Go Forward buttons use these; touch and hold one to jump. Previous and Next on the lock screen, in Control Center and CarPlay, on headphones and in the car move like Go Back and Go Forward.", comment: "Skip Steps, footer of the Buttons section (requests-9).")
            }
            Section {
                StepSummaryRow(slot: .siriGo, steps: steps)
                StepSummaryRow(slot: .siriJump, steps: steps)
            } header: {
                Text("Siri Only", comment: "Skip Steps section header: Siri's own steps, used by Siri and the Shortcuts app only (requests-9).")
            } footer: {
                Text("When you say “Audiobook Go Back” or “Audiobook Jump Forward”, Siri moves this far, so you never say a number. The same actions in the Shortcuts app do too.", comment: "Skip Steps, footer of the Siri Only section. The phrases are registered App Shortcut phrases (听书后退, 听书跳过).")
            }
        }
        .navigationTitle("Skip Steps")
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
