import Foundation
import ListeningContracts
import Testing
import TTSControl
import TTSPlanning
@testable import ListeningCoordinator

@Suite struct PreferencesTests {
    @Test func fixturesDirectoryIsBundled() {
        #expect(Bundle.module.url(forResource: "Fixtures", withExtension: nil) != nil)
    }

    @Test func theDefaultsAreThePlans() {
        let preferences = ListeningPreferences()
        #expect(preferences.localVoiceGrace == .seconds4)
        #expect(preferences.steps.track == .paragraph)
        #expect(preferences.steps.skip == SkipStep(amount: 30, unit: .second))
        #expect(preferences.steps.bigSkip == SkipStep(amount: 5, unit: .minute, kind: .bigSkip))
        #expect(preferences.keepReadySeconds == 20)
        #expect(preferences.speaksChapterTitles)
        #expect(preferences.skipsFrontMatter)
    }

    @Test func theRateIsKeptInItsRange() {
        #expect(ListeningPreferences(rate: 9).rate == PlaybackRate.range.upperBound)
        #expect(ListeningPreferences(rate: .nan).rate == PlaybackRate.normal)
    }
}
