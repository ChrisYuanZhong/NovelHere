import Foundation

/// The level of everything the renderer plays (`AudioRenderer.setOutputGain`): where it is
/// and where it is going, measured in seconds of rendered output so that it behaves the
/// same on a device and in the offline engine.
///
/// Stepped by `EngineAudioRenderer` once per service pass; the mixer smooths each step over
/// one render quantum.
struct OutputGainRamp {
    private var start: Float = 1
    private var target: Float = 1
    private var rampSeconds: TimeInterval = 0
    private var elapsedSeconds: TimeInterval = 0

    var current: Float {
        guard isMoving else { return target }
        return start + (target - start) * Float(elapsedSeconds / rampSeconds)
    }

    /// A ramp is under way: the level is not at its target yet.
    var isMoving: Bool { rampSeconds > 0 && elapsedSeconds < rampSeconds }

    /// Heads for `gain` (clamped to 0...1) over `seconds` of rendered output; 0 or less
    /// sets it at once. A value that is not a number changes nothing.
    mutating func set(_ gain: Float, over seconds: TimeInterval) {
        guard gain.isFinite else { return }
        start = current
        target = min(max(gain, 0), 1)
        rampSeconds = seconds.isFinite ? max(seconds, 0) : 0
        elapsedSeconds = 0
    }

    /// `seconds` more of output were rendered.
    mutating func advance(by seconds: TimeInterval) {
        guard seconds > 0, elapsedSeconds < rampSeconds else { return }
        elapsedSeconds += seconds
    }

    /// Ends the ramp at its target: nothing is audible, so there is no step to avoid.
    mutating func finish() {
        elapsedSeconds = rampSeconds
    }
}
