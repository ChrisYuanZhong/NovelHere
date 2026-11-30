import Foundation

/// How the player screens write their numbers, in the user's locale: durations as m:ss
/// (minutes keep counting past an hour, so a long chapter reads 75:03), characters with
/// grouping, hours with one decimal.
enum PlayerFormat {
    static func duration(_ seconds: TimeInterval) -> String {
        let whole = seconds.isFinite ? max(seconds, 0).rounded(.down) : 0
        return Duration.seconds(whole).formatted(.time(pattern: .minuteSecond))
    }

    static func count(_ value: Int) -> String {
        value.formatted(.number)
    }

    static func hours(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)))
    }

    /// A playback speed as the speed control shows it: "1×", "1.25×".
    static func rate(_ rate: Double) -> String {
        rate.formatted(.number.precision(.fractionLength(0...2))) + "×"
    }

    /// A playback speed as VoiceOver says it (design-2 §1.10): "Normal Speed" at exactly 1×,
    /// else "1.35 times" ("1.35 倍速").
    static func spokenRate(_ rate: Double) -> String {
        if rate == 1 { return String(localized: "Normal Speed") }
        let number = rate.formatted(.number.precision(.fractionLength(0...2)))
        return String(localized: "\(number) times", comment: "VoiceOver: a playback speed other than normal, such as “1.35 times”.")
    }

    /// Whole minutes in words ("15 minutes", "15分钟"), from the system's own unit names.
    static func minutes(_ minutes: Int) -> String {
        Duration.seconds(minutes * 60).formatted(.units(allowed: [.minutes], width: .wide))
    }
}
