import AppIntents
import Foundation
import ListeningCoordinator

/// The options of PLAN 8's `SetSleepTimer` shortcut ("Audiobook stop at end of chapter",
/// "听书本章结束后停止"): the player's minute options, the end of the chapter, or off.
enum SleepTimerOption: String, AppEnum {
    case fifteenMinutes, thirtyMinutes, sixtyMinutes, endOfChapter, off

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Sleep Timer"

    static let caseDisplayRepresentations: [SleepTimerOption: DisplayRepresentation] = [
        .fifteenMinutes: "15 Minutes",
        .thirtyMinutes: "30 Minutes",
        .sixtyMinutes: "60 Minutes",
        .endOfChapter: "End of Chapter",
        .off: "Off",
    ]

    /// The coordinator's setting; nil cancels the timer.
    var setting: SleepTimerSetting? {
        switch self {
        case .fifteenMinutes: .minutes(15)
        case .thirtyMinutes: .minutes(30)
        case .sixtyMinutes: .minutes(60)
        case .endOfChapter: .endOfChapter
        case .off: nil
        }
    }

    /// What Siri says once the timer is set; the minutes written out in the request's locale
    /// (`StatusSummary.minutes`: a format style does not survive the trip to Siri).
    func reply(in locale: Locale) -> LocalizedStringResource {
        switch setting {
        case nil:
            return "Sleep timer off."
        case .minutes(let minutes)?:
            let time = StatusSummary.minutes(.seconds(minutes * 60), in: locale)
            return "HereBook will stop in \(time)."
        case .endOfChapter?, .chapters?:
            return "HereBook will stop at the end of this chapter."
        }
    }
}
