import Foundation

/// How the player screens write their numbers, in the user's locale: durations as m:ss
/// (minutes keep counting past an hour, so a long chapter reads 75:03), characters with
/// grouping, hours with one decimal, and every speed the app shows or says (the Downloads
/// screens too).
nonisolated enum PlayerFormat {
    static func duration(_ seconds: TimeInterval) -> String {
        let whole = seconds.isFinite ? max(seconds, 0).rounded(.down) : 0
        return Duration.seconds(whole).formatted(.time(pattern: .minuteSecond))
    }

    /// `duration` as VoiceOver says it: "24 minutes, 2 seconds", from the system's own unit
    /// names (the figures of "24:02" are read as a time of day).
    static func spokenDuration(_ seconds: TimeInterval, locale: Locale = .current) -> String {
        let whole = seconds.isFinite ? max(seconds, 0).rounded(.down) : 0
        return Duration.seconds(whole).formatted(.units(allowed: [.minutes, .seconds], width: .wide).locale(locale))
    }

    static func count(_ value: Int) -> String {
        value.formatted(.number)
    }

    static func hours(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)))
    }

    /// A playback speed as the speed control shows it: "1×", "1.25×".
    static func rate(_ rate: Double, locale: Locale = .current) -> String {
        rate.formatted(.number.precision(.fractionLength(0...2)).locale(locale)) + "×"
    }

    /// A playback speed as VoiceOver says it (design-2 §1.10): "Normal Speed" at exactly 1×,
    /// else "1.35 times" ("1.35 倍速").
    static func spokenRate(_ rate: Double, locale: Locale = .current) -> String {
        var resource: LocalizedStringResource
        if rate == 1 {
            resource = "Normal Speed"
        } else {
            let number = rate.formatted(.number.precision(.fractionLength(0...2)).locale(locale))
            resource = LocalizedStringResource(
                "\(number) times", comment: "VoiceOver: a playback speed other than normal, such as “1.35 times”.")
        }
        resource.locale = locale
        return String(localized: resource)
    }

    /// A voice as the status line and the notices name it: a display name stays as it is;
    /// an Azure voice name ("zh-CN-XiaoxiaoMultilingualNeural", what the Short-term Buffer
    /// knows of its voice) loses its locale and the "Neural" ending ("XiaoxiaoMultilingual").
    static func voiceName(_ name: String) -> String {
        let parts = name.split(separator: "-", maxSplits: 2)
        guard parts.count == 3, parts[0].count == 2 || parts[0].count == 3, parts[1].count >= 2 else { return name }
        var short = String(parts[2])
        if short.hasSuffix("Neural"), short.count > "Neural".count { short.removeLast("Neural".count) }
        return short
    }

    /// Whole minutes in words ("15 minutes", "15分钟"; abbreviated "15 min"), from the
    /// system's own unit names.
    static func minutes(_ minutes: Int, width: Duration.UnitsFormatStyle.UnitWidth = .wide) -> String {
        Duration.seconds(minutes * 60).formatted(.units(allowed: [.minutes], width: width))
    }
}
