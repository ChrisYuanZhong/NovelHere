import Listening
import ListeningCoordinator
import SwiftUI

/// The sleep timer menu's label: "Sleep Timer" while none runs, else what is left — a
/// countdown for minutes (to `NowPlayingParts.sleepTimerDeadline`), the chapter ends still
/// to come for the chapter settings.
struct PlayerSleepTimerLabel: View {
    @Environment(AppModel.self) private var model
    let status: SleepTimerStatus?

    var body: some View {
        let deadline = model.playing.sleepTimerDeadline
        Label {
            if let deadline {
                Text(timerInterval: Date.now...max(deadline, .now), countsDown: true, showsHours: true)
                    .monospacedDigit()
            } else if let left = status?.chapterEndsLeft, left > 1 {
                Text("\(left) chapters left")
            } else if status != nil {
                Text("End of chapter")
            } else {
                Text("Sleep Timer")
            }
        } icon: {
            Image(systemName: status == nil ? "moon.zzz" : "moon.zzz.fill")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Sleep Timer"))
        .accessibilityValue(accessibilityValue(deadline: deadline))
    }

    private func accessibilityValue(deadline: Date?) -> Text {
        if let deadline {
            let minutes = Int((max(deadline.timeIntervalSinceNow, 0) / 60).rounded(.up))
            return Text(verbatim: PlayerFormat.minutes(minutes))
        }
        if let left = status?.chapterEndsLeft, left > 1 { return Text("\(left) chapters left") }
        if status != nil { return Text("End of chapter") }
        return Text("Off")
    }
}
