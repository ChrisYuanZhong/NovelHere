import Foundation
import ListeningContracts
import Testing

/// design-2 §1.2: the speed's grid and its SSML form.
@Suite struct PlaybackRateTests {
    @Test func normalizedClampsThenRoundsToTheGrid() {
        #expect(PlaybackRate.step == 0.05)
        #expect(PlaybackRate.normalized(1.333) == 1.35)
        #expect(PlaybackRate.normalized(1.32) == 1.3)
        #expect(PlaybackRate.normalized(2.5) == 2)
        #expect(PlaybackRate.normalized(3) == 2)
        #expect(PlaybackRate.normalized(0.1) == 0.5)
        #expect(PlaybackRate.normalized(.nan) == 1)
        #expect(PlaybackRate.normalized(.infinity) == 1)
        #expect(PlaybackRate.normalized(-.infinity) == 1)
        // The result is `==` the literal, so the fingerprint text is stable.
        for (value, expected) in [(0.75, 0.75), (1.15, 1.15), (1.45, 1.45), (1.85, 1.85), (1.999, 2.0), (0.524, 0.5)] {
            #expect(PlaybackRate.normalized(value) == expected)
        }
        // Every grid point is a fixed point.
        for step in 10...40 {
            let value = Double(step) / 20
            #expect(PlaybackRate.normalized(value) == value)
            #expect(PlaybackRate.normalized(PlaybackRate.normalized(value)) == PlaybackRate.normalized(value))
        }
    }

    @Test func ssmlRateIsNilAtOneAndTwoDecimalsOtherwise() {
        #expect(PlaybackRate.ssmlRate(1) == nil)
        #expect(PlaybackRate.ssmlRate(1.01) == nil)
        #expect(PlaybackRate.ssmlRate(1.35) == "1.35")
        #expect(PlaybackRate.ssmlRate(1.333) == "1.35")
        #expect(PlaybackRate.ssmlRate(0.75) == "0.75")
        #expect(PlaybackRate.ssmlRate(0.5) == "0.50")
        #expect(PlaybackRate.ssmlRate(2) == "2.00")
        #expect(PlaybackRate.ssmlRate(1.05) == "1.05")
        #expect(PlaybackRate.ssmlRate(1.1) == "1.10")
        #expect(PlaybackRate.ssmlRate(.nan) == nil)
        for step in 10...40 where step != 20 {
            let text = PlaybackRate.ssmlRate(Double(step) / 20)
            #expect(text?.count == 4)
            #expect(text.flatMap { Double($0) } == Double(step) / 20)
        }
    }

    /// The same under a locale with a decimal comma: the form never follows the locale.
    @Test func ssmlRateIgnoresTheLocale() {
        let german = Locale(identifier: "de_DE")
        #expect((1.35).formatted(.number.locale(german)) == "1,35")
        #expect(PlaybackRate.ssmlRate(1.35) == "1.35")
        #expect(PlaybackRate.ssmlRate(0.75) == "0.75")
    }
}
