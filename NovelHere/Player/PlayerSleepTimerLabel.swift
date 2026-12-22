import Listening
import ListeningCoordinator
import SwiftUI

/// The sleep timer menu's label: "Sleep Timer" while none runs, else what is left — a
/// countdown for minutes (`NowPlayingParts.sleepTimerClock`: running, or standing still while
/// Count Only Listening Time holds it, decision 119), the chapter ends still to come for the
/// chapter settings.
struct PlayerSleepTimerLabel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isPlayerDrawn) private var isDrawn
    let status: SleepTimerStatus?

    var body: some View {
        let clock = model.playing.sleepTimerClock
        // The countdown updates itself; the spoken value is worked out again each time the
        // minutes left change (`MinutesLeftSchedule`), so VoiceOver reads what is shown. Held,
        // or not drawn (`isPlayerDrawn`), nothing ticks.
        TimelineView(MinutesLeftSchedule(deadline: isDrawn ? clock?.deadline : nil)) { context in
            label(clock: clock, now: max(context.date, .now))
        }
    }

    private func label(clock: NowPlayingParts.SleepTimerClock?, now: Date) -> some View {
        Label {
            if let clock {
                clock.text(ticks: isDrawn)
                    .monospacedDigit()
            } else if let left = status?.chapterEndsLeft, left > 1 {
                Text("\(left) chapters left")
            } else if status != nil {
                Text("End of chapter")
            } else {
                Text("Sleep Timer")
            }
        } icon: {
            PlayerPillSymbol(name: status == nil ? PlayerPillSymbol.sleepTimer : "moon.zzz.fill")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Sleep Timer"))
        .accessibilityValue(accessibilityValue(clock: clock, now: now))
    }

    private func accessibilityValue(clock: NowPlayingParts.SleepTimerClock?, now: Date) -> Text {
        if let clock {
            return Text(verbatim: PlayerFormat.minutes(clock.minutesLeft(at: now)))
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
        minutesLeft(seconds: deadline.timeIntervalSince(date))
    }

    /// The whole minutes in `seconds` left, rounded up as `minutesLeft(until:at:)` does.
    static func minutesLeft(seconds: TimeInterval) -> Int {
        Int((max(seconds, 0) / 60 - 1e-6).rounded(.up))
    }
}

extension NowPlayingParts.SleepTimerClock {
    /// When the minutes end while they count; nil while held (nothing ticks).
    var deadline: Date? {
        if case .counting(let until) = self { until } else { nil }
    }

    /// The countdown: running to the deadline, or standing still at the time left, written
    /// as the running one writes it, so the figure does not jump when it holds or goes on.
    /// (`Text(timerInterval:pauseTime:)` does not stand still in the app: on iOS 27 it runs
    /// on from the pause time, seen in the simulator.)
    /// `ticks` false: the running one too as it stands now.
    func text(ticks: Bool = true) -> Text {
        switch self {
        case .counting(let until):
            let start = Date.now
            guard ticks else { return Text(verbatim: Self.countdown(until.timeIntervalSince(start))) }
            return Text(timerInterval: start...max(until, start), countsDown: true, showsHours: true)
        case .held(let left):
            return Text(verbatim: Self.countdown(left))
        }
    }

    /// What the running countdown (`Text(timerInterval:countsDown:showsHours:)`) shows with
    /// `seconds` left: the whole seconds rounded up, as "m:ss", from an hour "h:mm:ss".
    nonisolated static func countdown(_ seconds: TimeInterval) -> String {
        let whole = Int(max(seconds, 0).rounded(.up))
        let hours = whole / 3600
        let minutes = whole % 3600 / 60
        let rest = whole % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }

    /// The whole minutes left at `date`, rounded up.
    func minutesLeft(at date: Date) -> Int {
        switch self {
        case .counting(let until): MinutesLeftSchedule.minutesLeft(until: until, at: date)
        case .held(let left): MinutesLeftSchedule.minutesLeft(seconds: left)
        }
    }
}
