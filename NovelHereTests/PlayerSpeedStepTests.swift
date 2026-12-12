import ListeningContracts
import Testing
@testable import NovelHere

/// The speed control's grid, 1× detent and steps over 0.5–2 (design.md §2.3, design-2
/// §1.10).
struct PlayerSpeedStepTests {
    private let range = PlaybackRate.range

    @Test(arguments: [
        (1.333, 1.35), (1.0, 1.0), (1.01, 1.0), (1.026, 1.05), (0.49, 0.5), (0.1, 0.5), (2.2, 2.0), (1.974, 1.95),
        (1.976, 2.0), (0.76, 0.75),
    ])
    func quantizedLandsOnTheGrid(raw: Double, expected: Double) {
        #expect(PlayerSpeedStep.quantized(raw, in: range) == expected)
    }

    /// Every value is k / 20, the same `Double` as its literal and as `PlaybackRate.normalized`.
    @Test func everyGridValueIsItsLiteral() {
        for k in 10...40 {
            let value = Double(k) / 20
            #expect(PlayerSpeedStep.quantized(value + 0.01, in: range) == PlaybackRate.normalized(value))
            #expect(PlayerSpeedStep.quantized(value, in: range) == value)
        }
        #expect(PlayerSpeedStep.quantized(1.35, in: range) == 1.35)
    }

    /// The lock screen's rates (`RemoteCommandConfiguration.supportedRates`) are fixed points.
    @Test(arguments: [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0])
    func lockScreenRatesAreFixedPoints(rate: Double) {
        #expect(PlayerSpeedStep.quantized(rate, in: range) == rate)
        #expect(PlayerSpeedStep.dragged(rate, from: rate, in: range) == rate)
    }

    @Test func notANumberIsNormal() {
        #expect(PlayerSpeedStep.quantized(.nan, in: range) == 1)
        #expect(PlayerSpeedStep.stepped(.nan, up: true, in: range) == 1)
    }

    /// The detent holds 1× while the finger is within 0.075 of it, once there.
    @Test(arguments: [(1.07, 1.0), (0.93, 1.0), (1.075, 1.0), (1.08, 1.1), (0.92, 0.9), (1.2, 1.2)])
    func dragFromOneIsSticky(raw: Double, expected: Double) {
        #expect(PlayerSpeedStep.dragged(raw, from: 1, in: range) == expected)
    }

    /// Away from 1× a drag follows the grid; it reaches 1× only by rounding to it.
    @Test(arguments: [(1.07, 1.05), (1.02, 1.0), (1.03, 1.05), (0.97, 0.95), (0.98, 1.0)])
    func dragElsewhereFollowsTheGrid(raw: Double, expected: Double) {
        #expect(PlayerSpeedStep.dragged(raw, from: 1.2, in: range) == expected)
    }

    @Test(arguments: [
        (1.0, true, 1.05), (1.0, false, 0.95), (1.333, true, 1.35), (1.333, false, 1.3), (1.35, true, 1.4),
        (1.35, false, 1.3), (2.0, true, 2.0), (0.5, false, 0.5), (1.95, true, 2.0), (0.55, false, 0.5),
    ])
    func steppedMovesOneGridStep(value: Double, up: Bool, expected: Double) {
        #expect(PlayerSpeedStep.stepped(value, up: up, in: range) == expected)
    }

    /// VoiceOver's steps hold at the ends of the range.
    @Test func stepsStopAtTheEnds() {
        #expect(PlayerSpeedStep.stepped(2, up: true, in: range) == 2)
        #expect(PlayerSpeedStep.stepped(2, up: false, in: range) == 1.95)
        #expect(PlayerSpeedStep.stepped(0.5, up: false, in: range) == 0.5)
    }

    /// An on-device voice whose fastest rate is 1.87×: the grid stops at 1.85.
    @Test func aNarrowerRangeKeepsToItsGrid() {
        let narrow = 0.5...1.87
        #expect(PlayerSpeedStep.quantized(1.9, in: narrow) == 1.85)
        #expect(PlayerSpeedStep.stepped(1.85, up: true, in: narrow) == 1.85)
        #expect(PlayerSpeedStep.stepped(2.0, up: false, in: narrow) == 1.85)
        #expect(PlayerSpeedStep.dragged(1.06, from: 1, in: narrow) == 1)
    }

    /// An OpenAI-compatible voice's 0.25-4: the same grid and detent, held at its ends.
    @Test func theWidestRangeKeepsToItsGrid() {
        let wide = 0.25...4.0
        #expect(PlayerSpeedStep.quantized(0.1, in: wide) == 0.25)
        #expect(PlayerSpeedStep.quantized(4.2, in: wide) == 4)
        #expect(PlayerSpeedStep.quantized(3.333, in: wide) == 3.35)
        #expect(PlayerSpeedStep.stepped(4, up: true, in: wide) == 4)
        #expect(PlayerSpeedStep.stepped(4, up: false, in: wide) == 3.95)
        #expect(PlayerSpeedStep.stepped(0.25, up: false, in: wide) == 0.25)
        #expect(PlayerSpeedStep.stepped(2, up: true, in: wide) == 2.05)
        #expect(PlayerSpeedStep.dragged(1.06, from: 1, in: wide) == 1)
        #expect(PlayerSpeedStep.dragged(1.08, from: 1, in: wide) == 1.1)
        for k in 5...80 {
            let value = Double(k) / 20
            #expect(PlayerSpeedStep.quantized(value, in: wide) == PlaybackRate.normalized(value))
        }
    }
}
