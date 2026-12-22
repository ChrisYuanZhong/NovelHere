import Listening
import ListeningCoordinator
import Storage
import SwiftUI
import TTSControl

/// 朗读: chapter titles and front matter (PLAN 6.11), whether the on-device voice stands in
/// for the server voice at all (Fall Back to On-Device Voice, decision 97) and how long to
/// wait for the server voice before it does, after the listener's command and when the
/// buffer runs out ("播放或跳转时", "缓冲用尽时", PLAN 6.7, decision 84), Play with Other Apps
/// and Book Volume (decision 151, in the full player too), Resume After Short
/// Interruptions (requests-8 decision 60), how a minutes sleep timer counts (Sleep Timer →
/// Count Only Listening Time, decision 119; its length is on the Siri Shortcuts page, the
/// app's one length), Show Sentence as Lyrics and its Line Length (decision 75), and the way
/// to 跳转步长 (PLAN 8). PLAN 6.6's usage reminder has no setting here until something shows
/// the reminder.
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
                Toggle(
                    "Fall Back to On-Device Voice",
                    isOn: pending.setting(ListeningSettings.fallsBackToOnDeviceVoice, in: model) { $0.fallsBackToOnDeviceVoice })
                // Without the fall-back the waits don't apply: hidden rather than dimmed (a
                // disabled menu picker still opens on iOS 26, and its label doesn't dim).
                if model.settings.fallsBackToOnDeviceVoice {
                    gracePicker("When You Play or Jump", ListeningSettings.playStartGrace) { $0.playStartGrace }
                    gracePicker("When the Buffer Runs Out", ListeningSettings.localVoiceGrace) { $0.localVoiceGrace }
                }
            } header: {
                Text("Wait for Server Voice")
            } footer: {
                if model.settings.fallsBackToOnDeviceVoice {
                    Text("How long NovelHere waits for the server voice before an on-device voice reads. When You Play or Jump also covers a change of speed or voice. When NovelHere finds the network or the voice's server can't be reached, the on-device voice reads at once. With Never Use On-Device Voice, or a wait of a minute or more, playback in the background pauses after a minute of silence until you press play.")
                } else {
                    Text("NovelHere waits for the server voice however long it takes, even when the network or the voice's server can't be reached. An on-device voice reads only when no server voice can be used, for a sentence where stored audio can't be joined cleanly, or for one the voice's server twice answered with something that isn't audio. Playback in the background pauses after a minute of silence until you press play.")
                }
            }
            Section {
                OtherAppsControls(pending: pending)
            } footer: {
                Text("The book keeps playing while you listen to music, watch videos, or play games. While the other app plays, the Lock Screen and headphone buttons control that app. Use the book's Live Activity, its button in Control Center, or Siri instead. When the other app stops, open NovelHere to get the buttons back.", comment: "Settings → Reading Aloud: footer under Play with Other Apps and Book Volume (decision 151).")
            }
            Section {
                Toggle(
                    "Resume After Short Interruptions",
                    isOn: pending.setting(ListeningSettings.resumesAfterBriefInterruptions, in: model) {
                        $0.resumesAfterBriefInterruptions
                    })
            } footer: {
                Text("When listening stops for just a moment, such as when you open the car door, NovelHere plays on even if iOS suggests staying paused. It never resumes from the iPhone speaker.")
            }
            Section {
                Toggle(
                    LocalizedStringResource(
                        "Count Only Listening Time",
                        comment: "Settings → Reading Aloud → Sleep Timer: the switch that makes a minutes sleep timer count down only while audio is heard (decision 119). Off by default."),
                    isOn: pending.setting(ListeningSettings.sleepTimerCountsListeningOnly, in: model) {
                        $0.sleepTimerCountsListeningOnly
                    })
            } header: {
                Text("Sleep Timer")
            } footer: {
                Text("The sleep timer counts down only while you're listening. It stands still while listening is paused, interrupted or waiting for audio, and goes on when you listen again. When this is off, it counts down from when you set it, even while paused.", comment: "Settings → Reading Aloud: footer of the Sleep Timer section, under Count Only Listening Time (decision 119).")
            }
            Section {
                Toggle(
                    "Show Sentence as Lyrics",
                    isOn: pending.setting(ListeningSettings.showsSentenceLyrics, in: model) { $0.showsSentenceLyrics })
                lineLength
                    .disabled(!model.settings.showsSentenceLyrics)
            } footer: {
                Text("The player and the lock screen show the sentence being read under the chapter title, like a song's lyrics. A long sentence is shown a line at a time, each line about Line Length long.")
            }
            Section {
                NavigationLink("Skip Steps") {
                    StepSettingsView()
                }
            }
        }
        .readableWidth()
        .navigationTitle("Reading Aloud")
        .saveFailureAlert($pending.failure)
    }

    /// One of the two waits for the cloud voice (decision 84): after a command of the
    /// listener (a Play, a move of the playhead, a change of speed or voice), and when the
    /// buffer runs out while playing on.
    private func gracePicker(
        _ title: LocalizedStringKey, _ key: SettingKey<LocalVoiceGrace>,
        _ value: @escaping (ListeningSettingsValues) -> LocalVoiceGrace
    ) -> some View {
        Picker(title, selection: pending.setting(key, in: model, value)) {
            ForEach(LocalVoiceGrace.allCases, id: \.self) { grace in
                Text(grace.text).tag(grace)
            }
        }
    }

    /// Line Length (decision 75), counted in the app language's characters: Chinese ones
    /// in Chinese (18 by default), Latin ones in English (40, as wide).
    private var lineLength: some View {
        let width = pending.setting(ListeningSettings.lyricLineWidth, in: model) { $0.lyricLineWidth }
        let unit = Self.countsChinese ? LyricLines.wideWidth : LyricLines.latinWidth
        let range = LyricLines.widths
        let count = Binding<Int>(
            get: { Int((Double(width.wrappedValue) / Double(unit)).rounded()) },
            set: { width.wrappedValue = min(max($0 * unit, range.lowerBound), range.upperBound) })
        let counts = Int((Double(range.lowerBound) / Double(unit)).rounded(.up))...(range.upperBound / unit)
        return StepperRow(
            title: Text("Line Length"), value: count, in: counts, step: 1,
            shown: Self.countsChinese
                ? String(localized: "\(count.wrappedValue) Chinese characters")
                : String(localized: "\(count.wrappedValue) characters"))
    }

    /// The app runs in Chinese: Line Length counts Chinese characters.
    private static var countsChinese: Bool {
        (Bundle.main.preferredLocalizations.first ?? "en").hasPrefix("zh")
    }
}
