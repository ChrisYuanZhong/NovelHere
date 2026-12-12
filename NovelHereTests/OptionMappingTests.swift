import ListeningContracts
import ListeningCoordinator
import ListeningShared
import Testing
import TTSPlanning
@testable import NovelHere

/// Each option of the App Shortcuts maps to the facade's call PLAN 8 names.
struct OptionMappingTests {
    @Test func navigateOptionsAreTheCoordinatorsActions() {
        for option in NavigateOption.allCases {
            #expect(option.action.rawValue == option.rawValue)
        }
        #expect(Set(NavigateOption.allCases.map(\.action)) == Set(NavigateAction.allCases))
    }

    /// Jump Back / Jump Forward keep the raw values of "Big Step" (requests-9), so personal
    /// shortcuts saved earlier keep working.
    @Test func theJumpOptionsKeepTheirRawValues() {
        #expect(NavigateOption.bigStepBack.rawValue == "bigStepBack")
        #expect(NavigateOption.bigStepForward.rawValue == "bigStepForward")
        #expect(NavigateOption(rawValue: "bigStepBack")?.action == .bigStepBack)
        #expect(SleepTimerOption.off.rawValue == "off")
        #expect(VoiceOption.automatic.rawValue == "automatic")
    }

    /// The diagnostics log names each option by its raw value (Off as `timerOff`), each one
    /// once (requests-9).
    @Test func everyOptionHasItsDiagnosticName() {
        let navigate = NavigateOption.allCases.map(\.diagnosticOption)
        #expect(navigate.map(\.rawValue) == NavigateOption.allCases.map(\.rawValue))
        let speed = SpeedOption.allCases.map(\.diagnosticOption)
        #expect(speed.map(\.rawValue) == SpeedOption.allCases.map(\.rawValue))
        let voice = VoiceOption.allCases.map(\.diagnosticOption)
        #expect(voice.map(\.rawValue) == VoiceOption.allCases.map(\.rawValue))
        let timer = SleepTimerOption.allCases.map(\.diagnosticOption)
        #expect(timer == [.fifteenMinutes, .thirtyMinutes, .sixtyMinutes, .endOfChapter, .timerOff])
        let all = navigate + speed + voice + timer
        #expect(Set(all).count == all.count)
        #expect(Set(all) == Set(IntentDiagnostic.Option.allCases))
    }

    // Within `PlaybackRate.range` (an Azure voice, the default) the steps end at 2x. Free
    // values (1.1, or 1.35 and 1.85 from "Set Speed") go to the nearer step in that
    // direction.
    @Test(arguments: [
        (1.0, 1.25), (1.25, 1.5), (1.75, 2.0), (2.0, 2.0), (1.1, 1.25), (0.5, 0.75), (1.35, 1.5), (1.85, 2.0),
        (0.55, 0.75), (0.3, 0.5),
    ])
    func fasterGoesToTheNextStep(current: Double, expected: Double) {
        #expect(SpeedOption.faster.rate(from: current) == expected)
    }

    @Test(arguments: [
        (1.0, 0.75), (0.75, 0.5), (0.5, 0.5), (2.0, 1.75), (1.1, 1.0), (2.2, 2.0), (1.35, 1.25), (0.6, 0.5),
        (1.95, 1.75),
    ])
    func slowerGoesToTheStepBelow(current: Double, expected: Double) {
        #expect(SpeedOption.slower.rate(from: current) == expected)
    }

    /// design-2 §1.2: the presets run from 0.5x to 2x; 2.5x and 3x are gone.
    @Test func normalAndPresetsAreFixedSpeeds() {
        #expect(SpeedOption.normal.rate(from: 2.5) == 1)
        let presets: [SpeedOption: Double] = [
            .x0_5: 0.5, .x0_75: 0.75, .x1_25: 1.25, .x1_5: 1.5, .x1_75: 1.75, .x2: 2,
        ]
        for (option, rate) in presets {
            #expect(option.rate(from: 1) == rate)
        }
        #expect(Set(SpeedOption.allCases) == Set(presets.keys).union([.faster, .slower, .normal]))
        #expect(SpeedOption(rawValue: "x2_5") == nil)
        #expect(SpeedOption(rawValue: "x3") == nil)
        #expect(SpeedOption.allCases.allSatisfy { (0.5...2).contains($0.rate(from: 1)) })
        #expect(SpeedOption.steps(in: PlaybackRate.range) == [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2])
        #expect(SpeedOption.steps(in: PlaybackRate.range) == RemoteCommandConfiguration().supportedRates)
        #expect(SpeedOption.steps(in: 0.25...4) == [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3, 3.5, 4])
    }

    /// An OpenAI-compatible voice (0.25x-4x): Faster and Slower step on past 2x and below
    /// 0.5x, and stay put at the ends.
    @Test(arguments: [(2.0, 2.5), (2.5, 3.0), (3.0, 3.5), (3.5, 4.0), (4.0, 4.0), (2.2, 2.5), (0.25, 0.5)])
    func fasterStepsOnWithinTheVoicesRange(current: Double, expected: Double) {
        #expect(SpeedOption.faster.rate(from: current, in: 0.25...4) == expected)
    }

    @Test(arguments: [(0.5, 0.25), (0.25, 0.25), (4.0, 3.5), (3.0, 2.5), (2.5, 2.0), (0.4, 0.25)])
    func slowerStepsOnWithinTheVoicesRange(current: Double, expected: Double) {
        #expect(SpeedOption.slower.rate(from: current, in: 0.25...4) == expected)
    }

    /// A Fixed Speed voice (owner, 2026-12-08): no speed is set, so Siri says the voice
    /// always speaks at 1×; a voice that changes speed steps within its own range.
    @Test func aFixedSpeedVoiceGetsNoSpeed() {
        for option in SpeedOption.allCases {
            #expect(option.rate(from: 1, for: .fixed) == nil)
            #expect(option.rate(from: 1.25, for: .full) == option.rate(from: 1.25, in: PlaybackRate.range))
        }
        #expect(SpeedOption.faster.rate(from: 2, for: .adjustable(0.25...4)) == 2.5)
    }

    /// Past the end of the range, Faster and Slower stay put: never the other way.
    @Test func fasterAndSlowerNeverMoveTheWrongWay() {
        #expect(SpeedOption.faster.rate(from: 3, in: PlaybackRate.range) == 3)
        #expect(SpeedOption.slower.rate(from: 0.25, in: PlaybackRate.range) == 0.25)
        #expect(SpeedOption.faster.rate(from: 1.8, in: 0.5...1.8) == 1.8)
    }

    /// "Set Speed" takes 0.25 to 4 and lands on the 0.05 grid (design-2 §1.2); the
    /// coordinator holds it to the voice's own range.
    @Test(arguments: [
        (1.333, 1.35), (1.0, 1.0), (0.5, 0.5), (2.0, 2.0), (3.0, 3.0), (0.1, 0.25), (1.27, 1.25), (5.0, 4.0),
    ])
    func setSpeedValuesAreOnTheGrid(speed: Double, expected: Double) {
        #expect(SetRateValueIntent.rate(for: speed) == expected)
    }

    @Test func sleepTimerOptions() {
        #expect(SleepTimerOption.fifteenMinutes.setting == .minutes(15))
        #expect(SleepTimerOption.thirtyMinutes.setting == .minutes(30))
        #expect(SleepTimerOption.sixtyMinutes.setting == .minutes(60))
        #expect(SleepTimerOption.endOfChapter.setting == .endOfChapter)
        #expect(SleepTimerOption.off.setting == nil)
    }

    @Test func voiceOptions() {
        #expect(VoiceOption.primaryCloud.preference == .primaryCloud)
        #expect(VoiceOption.nextCloud.preference == .nextCloud)
        #expect(VoiceOption.onDevice.preference == .onDevice)
        #expect(VoiceOption.automatic.preference == .automatic)
    }

    @Test func playFromOptions() {
        #expect(PlayFromOption.whereLeftOff.openPosition == .resume)
        #expect(PlayFromOption.chapterStart.openPosition == .chapterStart)
        #expect(PlayFromOption.bookStart.openPosition == .bookStart)
    }

    @Test func seekUnitsAndDirections() {
        let units: [SeekUnitOption: SeekUnit] = [
            .sentences: .sentence, .paragraphs: .paragraph, .characters: .character, .words: .word,
            .seconds: .second, .minutes: .minute, .chapters: .chapter,
        ]
        for (option, unit) in units {
            #expect(option.unit == unit)
        }
        #expect(Set(SeekUnitOption.allCases.map(\.unit)) == Set(SeekUnit.allCases))
        #expect(SeekDirectionOption.back.direction == .backward)
        #expect(SeekDirectionOption.forward.direction == .forward)
    }
}
