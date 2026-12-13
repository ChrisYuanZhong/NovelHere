import AppIntents

/// PLAN 8's App Shortcuts: seven of the ten slots, usable by voice with no setup, in the
/// order people use them most (requests-4 decision 24; Settings → Siri Shortcuts lists them
/// the same way). Every title and short title starts with "Audiobook" / 听书 (decision 22),
/// and every phrase names the app ("Audiobook", "听书" and "NovelHere" are registered as
/// alternative names next to the display name, NovelHere, 书在 in Chinese (decision 125),
/// Info.plist `INAlternativeAppNames`; Apple's rule for App Shortcuts), holds at most one
/// option, and no number: step sizes are set in the app, and the sleep timer's own length on
/// the Siri Shortcuts page. English is primary; the Chinese phrases are the translations in
/// AppShortcuts.xcstrings.
///
/// An option's title is the words said after the app name ("Last Paragraph" / 上一段): the
/// build expands a phrase with each option's title only, never its synonyms, so a title
/// starting with "Audiobook" made "Audiobook Audiobook Last Paragraph" and Siri never
/// matched "Audiobook last paragraph" (requests-9). The Shortcuts app and Spotlight title
/// an option's tile with the same words (a parameter presentation's summary does not change
/// it, measured on iOS 27.1): the one exception to decision 22. Intent titles and short
/// titles keep the prefix.
struct NovelHereShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ContinueListeningIntent(),
            phrases: [
                "\(.applicationName) continue",
                "Continue \(.applicationName)",
                "\(.applicationName) continue listening",
                "\(.applicationName) resume",
                "Resume \(.applicationName)",
                "\(.applicationName) play",
            ],
            shortTitle: "Audiobook Continue", systemImageName: "play.fill")
        AppShortcut(
            intent: PausePlaybackIntent(),
            phrases: [
                "\(.applicationName) pause",
                "Pause \(.applicationName)",
                "\(.applicationName) pause reading",
            ],
            shortTitle: "Audiobook Pause", systemImageName: "pause.fill")
        AppShortcut(
            intent: NavigateIntent(),
            phrases: [
                "\(.applicationName) \(\.$move)",
                "\(\.$move) in \(.applicationName)",
                "\(\.$move) with \(.applicationName)",
            ],
            shortTitle: "Audiobook Move", systemImageName: "arrow.left.arrow.right")
        AppShortcut(
            intent: SetSleepTimerIntent(),
            phrases: [
                "\(.applicationName) stop at \(\.$timer)",
                "\(.applicationName) sleep timer",
                "\(.applicationName) sleep timer \(\.$timer)",
                "\(.applicationName) set sleep timer to \(\.$timer)",
                "\(.applicationName) set a sleep timer",
                "\(.applicationName) \(\.$timer)",
            ],
            shortTitle: "Audiobook Sleep Timer", systemImageName: "moon.zzz")
        AppShortcut(
            intent: SetRateIntent(),
            phrases: [
                "\(.applicationName) \(\.$speed)",
                "\(.applicationName) read \(\.$speed)",
                "Make \(.applicationName) \(\.$speed)",
            ],
            shortTitle: "Audiobook Speed", systemImageName: "gauge.with.dots.needle.50percent")
        AppShortcut(
            intent: GetReadingStatusIntent(),
            phrases: [
                "\(.applicationName) where am I",
                "Where am I in \(.applicationName)",
                "\(.applicationName) status",
                "\(.applicationName) how far am I",
            ],
            shortTitle: "Audiobook Where Am I", systemImageName: "book.pages")
        AppShortcut(
            intent: SwitchVoiceIntent(),
            phrases: [
                "\(.applicationName) use \(\.$voice)",
                "\(.applicationName) switch to \(\.$voice)",
                "\(.applicationName) read with \(\.$voice)",
            ],
            shortTitle: "Audiobook Switch Voice", systemImageName: "person.wave.2")
    }
}
