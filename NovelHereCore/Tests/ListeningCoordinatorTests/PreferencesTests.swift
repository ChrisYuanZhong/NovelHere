import Foundation
import ListeningContracts
import Testing
import TTSControl
import TTSPlanning
import ListeningShared
@testable import ListeningCoordinator

@Suite struct PreferencesTests {
    @Test func fixturesDirectoryIsBundled() {
        #expect(Bundle.module.url(forResource: "Fixtures", withExtension: nil) != nil)
    }

    @Test func theDefaultsAreThePlans() {
        let preferences = ListeningPreferences()
        #expect(preferences.localVoiceGrace == .seconds4)
        #expect(preferences.playStartGrace == .seconds10)
        // decision 123: the buttons 1 sentence and 1 minute, Siri 2 sentences and 2 minutes.
        #expect(preferences.steps.skip == SkipStep(amount: 1, unit: .sentence))
        #expect(preferences.steps.bigSkip == SkipStep(amount: 1, unit: .minute, kind: .bigSkip))
        #expect(preferences.steps.siriSkip == SkipStep(amount: 2, unit: .sentence, kind: .siriSkip))
        #expect(preferences.steps.siriBigSkip == SkipStep(amount: 2, unit: .minute, kind: .siriBigSkip))
        #expect(preferences.keepReadySeconds == 20)
        #expect(preferences.speaksChapterTitles)
        // decision 123: front matter is read aloud unless the user turns skipping on.
        #expect(!preferences.skipsFrontMatter)
    }

    @Test func theRateIsKeptInItsRange() {
        #expect(ListeningPreferences(speeds: .all(9)).speeds.fallback == PlaybackRate.range.upperBound)
        #expect(ListeningPreferences(speeds: .all(.nan)).speeds.onDevice == PlaybackRate.normal)
        #expect(ListeningPreferences().playFirstOrder == .default)
    }

    /// requests-6 decision 49: every voice has its own speed, each in its range.
    @Test func eachVoiceHasItsOwnSpeed() {
        let speeds = VoiceSpeeds(cloud: ["a": 1.25, "b": 9], fallback: 1, onDevice: 0.8)
        #expect(speeds.speed(of: .cloud(configID: "a")) == 1.25)
        #expect(speeds.speed(of: .cloud(configID: "b")) == PlaybackRate.range.upperBound)
        #expect(speeds.speed(of: .cloud(configID: "c")) == 1)
        #expect(speeds.speed(of: .onDevice) == 0.8)
        let changed = speeds.setting(1.5, for: .cloud(configID: "c")).setting(1.03, for: .onDevice)
        #expect(changed.speed(ofConfig: "c") == 1.5)
        #expect(changed.onDevice == PlaybackRate.normalized(1.03))
        #expect(changed.changes(from: speeds).map(\.voice) == [.cloud(configID: "c"), .onDevice])
        #expect(VoiceSpeeds.all(1.5).speed(of: .cloud(configID: "x")) == 1.5)
        #expect(PlaybackCoordinator.changedVoices(from: speeds, to: changed, including: .cloud(configID: "a"))
            == [.cloud(configID: "c"), .onDevice])
        #expect(PlaybackCoordinator.changedVoices(from: .all(1), to: .all(1.5), including: .cloud(configID: "a"))
            == [.onDevice, .cloud(configID: "a")])
    }

    /// Each voice's speed is held to its own range (`ranges`): an OpenAI-compatible voice's
    /// 0.25-4; a config the table has no range for, and the on-device voice, 0.5-2.
    @Test func eachSpeedIsHeldToItsVoicesRange() {
        let speeds = VoiceSpeeds(cloud: ["o": 3, "a": 3], ranges: ["o": 0.25...4])
        #expect(speeds.speed(of: .cloud(configID: "o")) == 3)
        #expect(speeds.speed(of: .cloud(configID: "a")) == 2)
        #expect(speeds.range(of: .cloud(configID: "o")) == 0.25...4)
        #expect(speeds.range(of: .cloud(configID: "a")) == PlaybackRate.range)
        #expect(speeds.range(of: .onDevice) == PlaybackRate.range)
        #expect(speeds.setting(9, for: .cloud(configID: "o")).speed(ofConfig: "o") == 4)
        #expect(speeds.setting(0.1, for: .cloud(configID: "o")).speed(ofConfig: "o") == 0.25)
        #expect(speeds.setting(3.333, for: .cloud(configID: "o")).speed(ofConfig: "o") == 3.35)
        #expect(speeds.setting(9, for: .cloud(configID: "a")).speed(ofConfig: "a") == 2)
        #expect(speeds.setting(9, for: .onDevice).onDevice == 2)
        #expect(VoiceSpeeds(onDevice: 0.1).onDevice == 0.5)
        // A setting keeps the ranges.
        #expect(speeds.setting(1.5, for: .onDevice).ranges == speeds.ranges)
    }
}
