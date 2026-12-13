import CoreModel
import Testing
import TTSPlanning

/// design-2 §3: a step keeps an amount per unit, with defaults per kind of step.
@Suite struct StepSettingsTests {
    @Test func theDefaultsPerUnitAndKindAreTheDesigns() {
        let skip: [SkipUnit: Int] = [.second: 30, .minute: 1, .sentence: 1, .paragraph: 1, .character: 100]
        let bigSkip: [SkipUnit: Int] = [.second: 120, .minute: 1, .sentence: 10, .paragraph: 3, .character: 1000]
        // Siri's: twice the buttons' in the default units, the buttons' in the others (decision 123).
        let siriSkip: [SkipUnit: Int] = [.second: 30, .minute: 1, .sentence: 2, .paragraph: 1, .character: 100]
        let siriBigSkip: [SkipUnit: Int] = [.second: 120, .minute: 2, .sentence: 10, .paragraph: 3, .character: 1000]
        for unit in SkipUnit.allCases {
            #expect(SkipStep.defaultAmount(unit, .skip) == skip[unit])
            #expect(SkipStep.defaultAmount(unit, .bigSkip) == bigSkip[unit])
            #expect(SkipStep.defaultAmount(unit, .siriSkip) == siriSkip[unit])
            #expect(SkipStep.defaultAmount(unit, .siriBigSkip) == siriBigSkip[unit])
            for kind in SkipStep.Kind.allCases {
                #expect(SkipStep.amountRange.contains(SkipStep.defaultAmount(unit, kind)))
            }
        }
        // decision 123: Go Back / Go Forward is 1 sentence, Jump Back / Jump Forward 1 minute.
        #expect(StepSettings().skip.unit == .sentence)
        #expect(StepSettings().skip.amount == 1)
        #expect(StepSettings().bigSkip.unit == .minute)
        #expect(StepSettings().bigSkip.amount == 1)
        #expect(StepSettings().skip.amounts.isEmpty)
        #expect(StepSettings().bigSkip.amounts.isEmpty)
        #expect(StepSettings.defaultSkip.kind == .skip)
        #expect(StepSettings.defaultBigSkip.kind == .bigSkip)
    }

    /// Switching the unit shows that unit's amount: the one set for it, else its default.
    @Test func eachUnitKeepsItsOwnAmount() {
        var step = SkipStep(.skip, unit: .second)
        #expect(step.amount == 30)
        step.amount = 45
        #expect(step.amount == 45)
        step.unit = .sentence
        #expect(step.amount == 1)
        step.amount = 3
        step.unit = .character
        #expect(step.amount == 100)
        step.unit = .second
        #expect(step.amount == 45)
        step.unit = .sentence
        #expect(step.amount == 3)
        #expect(step.amounts == [.second: 45, .sentence: 3])

        var big = StepSettings.defaultBigSkip
        big.unit = .paragraph
        #expect(big.amount == 3)
        big.unit = .second
        #expect(big.amount == 120)
        #expect(big.seconds == 120)
    }

    @Test func amountsStayInRange() {
        var step = SkipStep(.skip, unit: .minute, amounts: [.minute: 0, .character: 5_000])
        #expect(step.amount == 1)
        #expect(step.amount(in: .character) == SkipStep.amountRange.upperBound)
        step.amount = -3
        #expect(step.amount == 1)
        step.amount = 1_001
        #expect(step.amount == 1_000)
        #expect(SkipStep.amountRange == 1...1_000)
    }

    /// The initializer every older caller uses still makes the same step.
    @Test func theAmountAndUnitInitializerSetsThatUnitOnly() {
        let step = SkipStep(amount: 2, unit: .sentence)
        #expect(step.kind == .skip)
        #expect(step.unit == .sentence)
        #expect(step.amount == 2)
        #expect(step.amounts == [.sentence: 2])
        #expect(step.amount(in: .second) == 30)
        let big = SkipStep(amount: 2, unit: .paragraph, kind: .bigSkip)
        #expect(big.amount(in: .sentence) == 10)
    }

    /// Equal steps behave alike: a default written out equals the default left unset.
    @Test func stepsAreEqualWhenTheyBehaveAlike() {
        #expect(SkipStep(amount: 1, unit: .sentence) == StepSettings.defaultSkip)
        #expect(SkipStep(amount: 1, unit: .minute, kind: .bigSkip) == StepSettings.defaultBigSkip)
        #expect(SkipStep(amount: 1, unit: .minute) != StepSettings.defaultBigSkip)
        #expect(SkipStep(amount: 2, unit: .sentence, kind: .siriSkip) == StepSettings.defaultSiriSkip)
        #expect(SkipStep(amount: 2, unit: .minute, kind: .siriBigSkip) == StepSettings.defaultSiriBigSkip)
        #expect(SkipStep(amount: 30, unit: .sentence) != SkipStep(amount: 30, unit: .second))
        var other = StepSettings.defaultSkip
        other.unit = .paragraph
        other.amount = 4
        other.unit = .sentence
        #expect(other != StepSettings.defaultSkip)
        let set: Set<SkipStep> = [SkipStep(amount: 1, unit: .sentence), StepSettings.defaultSkip]
        #expect(set.count == 1)
    }

    @Test func theStepperStepsAreTheDesigns() {
        #expect(SkipUnit.second.stepperStep == 5)
        #expect(SkipUnit.character.stepperStep == 10)
        #expect(SkipUnit.minute.stepperStep == 1)
        #expect(SkipUnit.sentence.stepperStep == 1)
        #expect(SkipUnit.paragraph.stepperStep == 1)
    }

    /// A stepper tap lands on whole multiples of its step, never below 1 (requests-9).
    @Test func theStepperLandsOnItsGrid() {
        var seconds: [Int] = [1]
        for _ in 0..<3 { seconds.append(SkipUnit.second.steppedAmount(from: seconds.last!, up: true)) }
        #expect(seconds == [1, 5, 10, 15])
        #expect(SkipUnit.second.steppedAmount(from: 7, up: true) == 10)
        #expect(SkipUnit.second.steppedAmount(from: 7, up: false) == 5)
        #expect(SkipUnit.second.steppedAmount(from: 5, up: false) == 1)
        #expect(SkipUnit.second.steppedAmount(from: 1, up: false) == 1)
        #expect(SkipUnit.character.steppedAmount(from: 1, up: true) == 10)
        #expect(SkipUnit.character.steppedAmount(from: 995, up: true) == 1_000)
        #expect(SkipUnit.character.steppedAmount(from: 1_000, up: true) == 1_000)
        #expect(SkipUnit.sentence.steppedAmount(from: 3, up: true) == 4)
        #expect(SkipUnit.sentence.steppedAmount(from: 3, up: false) == 2)
        #expect(SkipUnit.minute.steppedAmount(from: 1, up: false) == 1)
    }

    /// decision 123: Siri's steps start at 2 sentences and 2 minutes, of Siri's own kinds.
    @Test func siriStepsStartAtTheirOwnDefaults() {
        let steps = StepSettings()
        #expect(steps.siriSkip == SkipStep(amount: 2, unit: .sentence))
        #expect(steps.siriBigSkip == SkipStep(amount: 2, unit: .minute, kind: .bigSkip))
        #expect(steps.siriSkip.kind == .siriSkip)
        #expect(steps.siriBigSkip.kind == .siriBigSkip)
        #expect(steps.siriSkip.amounts.isEmpty)
        #expect(steps.siriBigSkip.amounts.isEmpty)
    }

    /// The buttons and Siri each read their own Go Back / Go Forward and Jump steps.
    @Test func eachSourceReadsItsOwnSteps() {
        let steps = StepSettings(
            skip: SkipStep(amount: 2, unit: .sentence), bigSkip: SkipStep(amount: 3, unit: .paragraph, kind: .bigSkip),
            siriSkip: SkipStep(amount: 45, unit: .second), siriBigSkip: SkipStep(amount: 10, unit: .minute, kind: .bigSkip))
        #expect(steps.goStep(.buttons) == SkipStep(amount: 2, unit: .sentence))
        #expect(steps.jumpStep(.buttons) == SkipStep(amount: 3, unit: .paragraph, kind: .bigSkip))
        #expect(steps.goStep(.siri) == SkipStep(amount: 45, unit: .second))
        #expect(steps.jumpStep(.siri) == SkipStep(amount: 10, unit: .minute, kind: .bigSkip))
        #expect(StepSource.allCases == [.buttons, .siri])
    }

    @Test func theSeekIsInTheCurrentUnit() {
        var step = SkipStep(.bigSkip)
        step.unit = .character
        #expect(step.request(.forward) == SeekRequest(amount: 1000, unit: .character, direction: .forward))
        #expect(step.seconds == nil)
        step.unit = .minute
        #expect(step.seconds == 60)
    }
}
