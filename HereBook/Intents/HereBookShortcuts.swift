import AppIntents

/// PLAN 8's v1 App Shortcuts: seven of the ten slots, usable by voice with no setup. Every
/// phrase names the app ("Audiobook" and "听书" are registered as alternative names next to
/// HereBook, Info.plist `INAlternativeAppNames`), holds at most one option, and no number:
/// step sizes are set in the app. English is primary; the Chinese phrases are the
/// translations in AppShortcuts.xcstrings.
struct HereBookShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlayBookIntent(),
            phrases: [
                "\(.applicationName) continue",
                "Continue \(.applicationName)",
                "\(.applicationName) resume",
                "Resume \(.applicationName)",
                "\(.applicationName) play",
            ],
            shortTitle: "Continue", systemImageName: "play.fill")
        AppShortcut(
            intent: PausePlaybackIntent(),
            phrases: [
                "\(.applicationName) pause",
                "Pause \(.applicationName)",
                "\(.applicationName) pause reading",
            ],
            shortTitle: "Pause", systemImageName: "pause.fill")
        AppShortcut(
            intent: NavigateIntent(),
            phrases: [
                "\(.applicationName) \(\.$move)",
                "\(\.$move) in \(.applicationName)",
                "\(\.$move) with \(.applicationName)",
            ],
            shortTitle: "Move in Book", systemImageName: "arrow.left.arrow.right")
        AppShortcut(
            intent: SetRateIntent(),
            phrases: [
                "\(.applicationName) \(\.$speed)",
                "\(.applicationName) read \(\.$speed)",
                "Make \(.applicationName) \(\.$speed)",
            ],
            shortTitle: "Change Speed", systemImageName: "gauge.with.dots.needle.50percent")
        AppShortcut(
            intent: SetSleepTimerIntent(),
            phrases: [
                "\(.applicationName) stop at \(\.$timer)",
                "\(.applicationName) sleep timer \(\.$timer)",
                "\(.applicationName) set sleep timer to \(\.$timer)",
            ],
            shortTitle: "Sleep Timer", systemImageName: "moon.zzz")
        AppShortcut(
            intent: SwitchVoiceIntent(),
            phrases: [
                "\(.applicationName) use \(\.$voice)",
                "\(.applicationName) switch to \(\.$voice)",
                "\(.applicationName) read with \(\.$voice)",
            ],
            shortTitle: "Switch Voice", systemImageName: "person.wave.2")
        AppShortcut(
            intent: GetReadingStatusIntent(),
            phrases: [
                "\(.applicationName) where am I",
                "Where am I in \(.applicationName)",
                "\(.applicationName) status",
                "\(.applicationName) how far am I",
            ],
            shortTitle: "Where Am I", systemImageName: "book.pages")
    }
}
