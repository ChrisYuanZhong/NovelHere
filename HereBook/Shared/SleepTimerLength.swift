import Foundation
import ListeningCoordinator

/// The app's one sleep timer length (requests-4 decision 23; owner, 2026-12-02: "only one
/// sleep timer settings config in the entire app"): 5 to 60 minutes in steps of 5, 15 by
/// default. The full player's sleep timer popover and Settings → Siri Shortcuts show and
/// set this same value, and "Audiobook sleep timer" (said with no length) runs it. Every
/// minutes timer set, by the player or by Siri with a length ("… 30 minutes"), becomes it
/// (`adopt`), so both screens always show the length last set.
///
/// Kept in the app's UserDefaults under `siri.sleepTimerMinutes` (plan C19; the name from
/// when only Siri used it, kept so a stored length survives): the intents run in the app
/// process (`allowedExecutionTargets = .main`), so they read the same defaults as the
/// screens, and the coordinator's `SleepTimerSetting.minutes` takes any length, so nothing
/// else needs to know about it.
///
/// The length only: whether those minutes count while nothing is heard is Settings →
/// Reading Aloud → Count Only Listening Time (decision 119), a `settings` row the coordinator
/// itself follows, so the player, Siri and the Home Screen all keep it.
nonisolated struct SleepTimerLength {
    static let key = "siri.sleepTimerMinutes"
    static let range = 5...60
    static let step = 5
    static let defaultMinutes = 15

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The stored length, on the grid; the default when nothing usable is stored.
    var minutes: Int {
        get {
            guard let stored = defaults.object(forKey: Self.key) as? NSNumber else { return Self.defaultMinutes }
            return Self.normalized(stored.doubleValue)
        }
        nonmutating set {
            defaults.set(Self.normalized(Double(newValue)), forKey: Self.key)
        }
    }

    /// A minutes timer was set: its length (on the grid) is the length from now on. The
    /// chapter settings and Off leave it as it is.
    func adopt(_ setting: SleepTimerSetting?) {
        if case .minutes(let minutes)? = setting { self.minutes = minutes }
    }

    /// `minutes` inside 5...60, rounded to the nearest 5 (halves round up); anything that
    /// is not a number is the default. Clamped first, so no value is too large for `Int`;
    /// both ends are on the grid, so rounding stays inside.
    static func normalized(_ minutes: Double) -> Int {
        guard minutes.isFinite else { return defaultMinutes }
        let clamped = min(max(minutes, Double(range.lowerBound)), Double(range.upperBound))
        return Int((clamped / Double(step)).rounded(.toNearestOrAwayFromZero)) * step
    }
}
