import Foundation

/// How long "Audiobook sleep timer" (said with no length) runs, set on Settings → Siri
/// Shortcuts (requests-4 decision 23): 5 to 60 minutes in steps of 5, 15 by default.
///
/// Kept in the app's UserDefaults under `siri.sleepTimerMinutes` (plan C19): the intents
/// run in the app process (`allowedExecutionTargets = .main`), so they read the same
/// defaults as the settings page, and the coordinator's `SleepTimerSetting.minutes` takes
/// any length, so nothing else needs to know about it.
nonisolated struct SiriSleepTimerLength {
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

    /// `minutes` inside 5...60, rounded to the nearest 5 (halves round up); anything that
    /// is not a number is the default. Clamped first, so no value is too large for `Int`;
    /// both ends are on the grid, so rounding stays inside.
    static func normalized(_ minutes: Double) -> Int {
        guard minutes.isFinite else { return defaultMinutes }
        let clamped = min(max(minutes, Double(range.lowerBound)), Double(range.upperBound))
        return Int((clamped / Double(step)).rounded(.toNearestOrAwayFromZero)) * step
    }
}
