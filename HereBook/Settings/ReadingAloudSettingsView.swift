import Listening
import Storage
import SwiftUI
import TTSControl

/// 朗读: chapter titles and front matter (PLAN 6.11), how long to wait for the cloud voice
/// before the on-device voice reads ("缓冲用尽时", PLAN 6.7), and the way to 跳转步长
/// (PLAN 8). PLAN 6.6's usage reminder has no setting here until something shows the
/// reminder.
struct ReadingAloudSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var pending = PendingChanges()

    var body: some View {
        Form {
            Section {
                Toggle(
                    "Read Chapter Titles",
                    isOn: pending.setting(ListeningSettings.speaksChapterTitles, in: model) { $0.speaksChapterTitles })
                Toggle(
                    "Skip Front Matter",
                    isOn: pending.setting(ListeningSettings.skipsFrontMatter, in: model) { $0.skipsFrontMatter })
            } footer: {
                Text("Front matter, such as the cover and the copyright page, is skipped when you listen from the start of a book.")
            }
            Section {
                Picker(
                    "Wait for Cloud Voice",
                    selection: pending.setting(ListeningSettings.localVoiceGrace, in: model) { $0.localVoiceGrace }
                ) {
                    ForEach(LocalVoiceGrace.allCases, id: \.self) { grace in
                        Text(grace.text).tag(grace)
                    }
                }
            } header: {
                Text("When the Buffer Runs Out")
            } footer: {
                Text("How long HereBook waits for cloud audio before an on-device voice reads on. With Never, or a wait of a minute or more, playback in the background pauses after a minute of silence until you press play.")
            }
            Section {
                NavigationLink("Skip Steps") {
                    StepSettingsView()
                }
            }
        }
        .navigationTitle("Reading Aloud")
        .saveFailureAlert($pending.failure)
    }
}
