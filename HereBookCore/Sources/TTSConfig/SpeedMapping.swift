import Foundation

/// Maps the other app's speed slider (`ratePercent`, 0...1) to a playback multiplier.
/// 0 -> 0.5x, 0.5 -> 1.0x, 1 -> 2.0x, i.e. m = 0.5 * 4^p.
public enum SpeedMapping {
    /// New configs start at normal speed whatever their `ratePercent` says; the mapping is
    /// applied only when the user asks to keep the original speed.
    public static let defaultMultiplier: Double = 1.0
    public static let multiplierRange: ClosedRange<Double> = 0.5...2.0

    public static func multiplier(forLegacyRatePercent ratePercent: Double) -> Double {
        guard ratePercent.isFinite else { return defaultMultiplier }
        let p = min(max(ratePercent, 0), 1)
        return min(max(0.5 * pow(4, p), multiplierRange.lowerBound), multiplierRange.upperBound)
    }

    /// Inverse of `multiplier(forLegacyRatePercent:)`, clamped to 0...1.
    public static func legacyRatePercent(forMultiplier multiplier: Double) -> Double {
        guard multiplier.isFinite, multiplier > 0 else { return 0.5 }
        return min(max(log(multiplier / 0.5) / log(4), 0), 1)
    }
}
