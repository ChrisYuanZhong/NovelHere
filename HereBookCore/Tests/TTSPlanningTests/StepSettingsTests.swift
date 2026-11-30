import CoreModel
import Testing
import TTSPlanning

/// design-2 §3: a step keeps an amount per unit, with defaults per kind of step.
@Suite struct StepSettingsTests {
    @Test func theDefaultsPerUnitAndKindAreTheDesigns() {
        let skip: [SkipUnit: Int] = [.second: 30, .minute: 1, .sentence: 1, .paragraph: 1, .character: 100]
        let bigSkip: [SkipUnit: Int] = [.second: 120, .minute: 5, .sentence: 10, .paragraph: 3, .character: 1000]
        for unit in SkipUnit.allCases {
            #expect(SkipStep.defaultAmount(unit, .skip) == skip[unit])
            #expect(SkipStep.defaultAmount(unit, .bigSkip) == bigSkip[unit])
            #expect(SkipStep.amountRange.contains(SkipStep.defaultAmount(unit, .skip)))
            #expect(SkipStep.amountRange.contains(SkipStep.defaultAmount(unit, .bigSkip)))
        }
        #expect(StepSettings().skip.unit == .second)
        #expect(StepSettings().skip.amount == 30)
        #expect(StepSettings().bigSkip.unit == .minute)
        #expect(StepSettings().bigSkip.amount == 5)
        #expect(StepSettings().skip.amounts.isEmpty)
        #expect(StepSettings().bigSkip.amounts.isEmpty)
        #expect(StepSettings.defaultSkip.kind == .skip)
        #expect(StepSettings.defaultBigSkip.kind == .bigSkip)
    }

    /// Switching the unit shows that unit's amount: the one set for it, else its default.
    @Test func eachUnitKeepsItsOwnAmount() {
        var step = StepSettings.defaultSkip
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
        #expect(SkipStep(amount: 30, unit: .second) == StepSettings.defaultSkip)
        #expect(SkipStep(amount: 5, unit: .minute, kind: .bigSkip) == StepSettings.defaultBigSkip)
        #expect(SkipStep(amount: 5, unit: .minute) != StepSettings.defaultBigSkip)
        #expect(SkipStep(amount: 30, unit: .sentence) != SkipStep(amount: 30, unit: .second))
        var other = StepSettings.defaultSkip
        other.unit = .sentence
        other.amount = 4
        other.unit = .second
        #expect(other != StepSettings.defaultSkip)
        let set: Set<SkipStep> = [SkipStep(amount: 30, unit: .second), StepSettings.defaultSkip]
        #expect(set.count == 1)
    }

    @Test func theStepperStepsAreTheDesigns() {
        #expect(SkipUnit.second.stepperStep == 5)
        #expect(SkipUnit.character.stepperStep == 10)
        #expect(SkipUnit.minute.stepperStep == 1)
        #expect(SkipUnit.sentence.stepperStep == 1)
        #expect(SkipUnit.paragraph.stepperStep == 1)
    }

    @Test func theSeekIsInTheCurrentUnit() {
        var step = SkipStep(.bigSkip)
        step.unit = .character
        #expect(step.request(.forward) == SeekRequest(amount: 1000, unit: .character, direction: .forward))
        #expect(step.seconds == nil)
        step.unit = .minute
        #expect(step.seconds == 300)
    }
}
