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
        // The countdown updates itself; the spoken value is worked out again each time the
        // minutes left change (`MinutesLeftSchedule`), so VoiceOver reads what is shown.
        TimelineView(MinutesLeftSchedule(deadline: deadline)) { context in
            label(deadline: deadline, now: context.date)
        }
    }

    private func label(deadline: Date?, now: Date) -> some View {
        Label {
            if let deadline {
                let start = Date.now
                Text(timerInterval: start...max(deadline, start), countsDown: true, showsHours: true)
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
        .accessibilityValue(accessibilityValue(deadline: deadline, now: now))
    }

    private func accessibilityValue(deadline: Date?, now: Date) -> Text {
        if let deadline {
            return Text(verbatim: PlayerFormat.minutes(MinutesLeftSchedule.minutesLeft(until: deadline, at: now)))
        }
        if let left = status?.chapterEndsLeft, left > 1 { return Text("\(left) chapters left") }
        if status != nil { return Text("End of chapter") }
        return Text(Self.idle)
    }

    /// No timer runs. Its own key: the catalog's "Off" is 关闭, which under the title
    /// 定时关闭 reads as an action; this one is 未开启.
    static let idle = LocalizedStringResource(
        "Sleep Timer: Off", defaultValue: "Off",
        comment: "Sleep timer: no timer runs (the popover's status line, the button's spoken value). zh-Hans 未开启.")
}

/// When a minutes timer's whole minutes left change: the start, then each minute before the
/// deadline, up to it. With no deadline only the start, so nothing ticks. Nonisolated: SwiftUI
/// may ask for the entries off the main actor.
nonisolated struct MinutesLeftSchedule: TimelineSchedule, Sendable {
    let deadline: Date?

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> [Date] {
        guard let deadline, deadline > startDate else { return [startDate] }
        let whole = Self.minutesLeft(until: deadline, at: startDate)
        // deadline - k minutes for k = whole - 1 ... 0: the minutes left drop at each.
        return [startDate] + stride(from: whole - 1, through: 0, by: -1).map { deadline.addingTimeInterval(-Double($0) * 60) }
    }

    /// The whole minutes left, rounded up (a moment's slack for the clock's arithmetic, so a
    /// date on a minute's boundary counts as that minute).
    static func minutesLeft(until deadline: Date, at date: Date) -> Int {
        let seconds = max(deadline.timeIntervalSince(date), 0)
        return Int((seconds / 60 - 1e-6).rounded(.up))
    }
}
