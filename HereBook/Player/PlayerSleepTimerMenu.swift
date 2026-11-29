import Listening
import ListeningCoordinator
import SwiftUI

/// The sleep timer (PLAN 6.9: minutes, end of chapter, N chapters; the coordinator fades
/// out). The menu's label shows what is left while one runs.
struct PlayerSleepTimerMenu: View {
    @Environment(AppModel.self) private var model

    /// The minute options are the ones Siri offers (PLAN 8 `SetSleepTimer`).
    private static let minuteOptions = [15, 30, 60]
    private static let chapterOptions = [2, 3, 5]

    var body: some View {
        Menu {
            Picker("Sleep Timer", selection: selection) {
                Text("Off").tag(Choice.off)
                Section {
                    ForEach(Self.minuteOptions, id: \.self) { minutes in
                        Text(verbatim: PlayerFormat.minutes(minutes)).tag(Choice.minutes(minutes))
                    }
                }
                Section {
                    Text("End of Chapter").tag(Choice.chapters(1))
                    ForEach(Self.chapterOptions, id: \.self) { count in
                        Text("End of \(count) Chapters").tag(Choice.chapters(count))
                    }
                }
            }
        } label: {
            PlayerSleepTimerLabel(status: model.nowPlaying.sleepTimer)
        }
    }

    private var selection: Binding<Choice> {
        Binding(
            get: { Choice(model.nowPlaying.sleepTimer?.setting) },
            set: { choice in Task { await model.services.coordinator.setSleepTimer(choice.setting) } })
    }

    /// `SleepTimerSetting` as a menu tag; `.endOfChapter` and `.chapters(1)` are one choice.
    private enum Choice: Hashable {
        case off
        case minutes(Int)
        case chapters(Int)

        init(_ setting: SleepTimerSetting?) {
            switch setting {
            case nil: self = .off
            case .minutes(let minutes)?: self = .minutes(minutes)
            case .endOfChapter?: self = .chapters(1)
            case .chapters(let count)?: self = .chapters(count)
            }
        }

        var setting: SleepTimerSetting? {
            switch self {
            case .off: nil
            case .minutes(let minutes): .minutes(minutes)
            case .chapters(1): .endOfChapter
            case .chapters(let count): .chapters(count)
            }
        }
    }
}
