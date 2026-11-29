import Foundation
import ListeningContracts
import Testing
import TTSControl
@testable import ListeningCoordinator

@Suite struct PreferencesTests {
    @Test func fixturesDirectoryIsBundled() {
        #expect(Bundle.module.url(forResource: "Fixtures", withExtension: nil) != nil)
    }

    @Test func theDefaultsAreThePlans() {
        let preferences = ListeningPreferences()
        #expect(preferences.localVoiceGrace == .seconds4)
        #expect(preferences.trackStep == .paragraph)
        #expect(preferences.stepSeconds == 30)
        #expect(preferences.keepReadySeconds == 20)
        #expect(preferences.speaksChapterTitles)
        #expect(preferences.skipsFrontMatter)
    }

    @Test func theRateIsKeptInItsRange() {
        #expect(ListeningPreferences(rate: 9).rate == PlaybackRate.range.upperBound)
        #expect(ListeningPreferences(rate: .nan).rate == PlaybackRate.normal)
    }
}
