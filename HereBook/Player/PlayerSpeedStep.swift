import Foundation

/// The speed control's grid, its 1× detent and its steps (design.md §2.3 over design-2
/// §1.10's range), pure. Every value it gives is `k / 20` for a whole `k`, so 1.35 is the
/// same `Double` as the literal 1.35 and the value stored (`PlaybackRate.normalized`) is the
/// value shown. Every function takes the range, which comes from the voice whose speed is
/// set (`SpeedSupport`): 0.5–2, 0.25–4 for an OpenAI-compatible voice, or less for an
/// on-device voice whose fastest rate is slower.
enum PlayerSpeedStep {
    /// The grid: 0.05.
    static let step = 0.05
    /// Grid steps in 1×: every value is `k / stepsPerUnit` for a whole `k` (`1 / step`, kept
    /// whole so the division gives the same `Double` as the literal).
    static let stepsPerUnit = 20
    /// How far a drag must move from 1× before it leaves 1× once it is there.
    static let detentReach = 0.075

    /// The grid value nearest `raw`, within the grid values inside `range`. A value that is
    /// not a number gives 1× (within the range).
    static func quantized(_ raw: Double, in range: ClosedRange<Double>) -> Double {
        let (low, high) = gridBounds(range)
        guard raw.isFinite else { return Double(min(max(stepsPerUnit, low), high)) / Double(stepsPerUnit) }
        let k = Int((raw * Double(stepsPerUnit)).rounded())
        return Double(min(max(k, low), high)) / Double(stepsPerUnit)
    }

    /// A drag's next value: the grid, except that 1× holds while the finger stays within
    /// `detentReach` of it once the value is 1× (a sticky detent).
    static func dragged(_ raw: Double, from current: Double, in range: ClosedRange<Double>) -> Double {
        if current == 1, range.contains(1), raw.isFinite, abs(raw - 1) <= detentReach { return 1 }
        return quantized(raw, in: range)
    }

    /// VoiceOver's adjustable action: the next grid value above (`up`) or below. A value off the grid
    /// (1.333 from Siri) goes to the nearer grid value in that direction (1.35 up, 1.30
    /// down). Held at the ends of the range.
    static func stepped(_ value: Double, up: Bool, in range: ClosedRange<Double>) -> Double {
        let (low, high) = gridBounds(range)
        guard value.isFinite else { return quantized(1, in: range) }
        let scaled = value * Double(stepsPerUnit)
        let k = up ? Int((scaled + 1e-6).rounded(.down)) + 1 : Int((scaled - 1e-6).rounded(.up)) - 1
        return Double(min(max(k, low), high)) / Double(stepsPerUnit)
    }

    /// The first and last grid steps (`k` of `k / 20`) inside `range`. A range narrower than
    /// one step gives the step nearest its middle.
    private static func gridBounds(_ range: ClosedRange<Double>) -> (Int, Int) {
        let low = Int((range.lowerBound * Double(stepsPerUnit) - 1e-6).rounded(.up))
        let high = Int((range.upperBound * Double(stepsPerUnit) + 1e-6).rounded(.down))
        guard low <= high else {
            let middle = Int(((range.lowerBound + range.upperBound) / 2 * Double(stepsPerUnit)).rounded())
            return (middle, middle)
        }
        return (low, high)
    }
}
