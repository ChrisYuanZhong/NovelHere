import AppIntents
import Foundation
import ListeningCoordinator

/// The options of PLAN 8's `SetSleepTimer` shortcut ("Audiobook stop at end of chapter",
/// "听书本章结束后停止"): the player's minute options, the end of the chapter, or off. Said
/// with no option ("Audiobook sleep timer"), the length set on Settings → Siri Shortcuts
/// runs (`SiriSleepTimerLength`). Titles carry the "Audiobook" prefix for the Shortcuts
/// app's tiles; the plain names are the synonyms Siri listens for (see `NavigateOption`).
enum SleepTimerOption: String, AppEnum {
    case fifteenMinutes, thirtyMinutes, sixtyMinutes, endOfChapter, off

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Sleep Timer"

    static let caseDisplayRepresentations: [SleepTimerOption: DisplayRepresentation] = [
        .fifteenMinutes: DisplayRepresentation(title: "Audiobook 15 Minutes", synonyms: ["15 Minutes"]),
        .thirtyMinutes: DisplayRepresentation(title: "Audiobook 30 Minutes", synonyms: ["30 Minutes"]),
        .sixtyMinutes: DisplayRepresentation(title: "Audiobook 60 Minutes", synonyms: ["60 Minutes"]),
        .endOfChapter: DisplayRepresentation(title: "Audiobook End of Chapter", synonyms: ["End of Chapter"]),
        .off: DisplayRepresentation(title: "Audiobook Timer Off", synonyms: ["Off"]),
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

    /// The setting for an option, or for none: the stored Siri length.
    static func setting(for option: SleepTimerOption?, length: SiriSleepTimerLength) -> SleepTimerSetting? {
        guard let option else { return .minutes(length.minutes) }
        return option.setting
    }

    /// What Siri says once the timer is set.
    func reply(in locale: Locale) -> LocalizedStringResource {
        Self.reply(to: setting, in: locale)
    }

    /// What Siri says once `setting` is in place; the minutes written out in the request's
    /// locale (`StatusSummary.minutes`: a format style does not survive the trip to Siri).
    static func reply(to setting: SleepTimerSetting?, in locale: Locale) -> LocalizedStringResource {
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
