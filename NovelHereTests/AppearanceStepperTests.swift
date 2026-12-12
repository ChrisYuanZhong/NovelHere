import Testing
@testable import NovelHere

/// The appearance steppers move one step at a time onto whole multiples of their step, so
/// a default between two multiples (Paragraph Spacing's 75% on a 10% step) moves 5 points
/// either way, not 15 up and 5 down.
struct AppearanceStepperTests {
    private let spacing: ClosedRange<Double> = 0...2

    @Test func aValueBetweenMultiplesMovesToTheNextOneEitherWay() {
        #expect(AppearanceStepper.stepped(from: 0.75, toward: 0.75 + 0.1, step: 0.1, in: spacing) == 0.8)
        #expect(AppearanceStepper.stepped(from: 0.75, toward: 0.75 - 0.1, step: 0.1, in: spacing) == 0.7)
    }

    @Test func aValueOnTheGridMovesOneWholeStep() {
        #expect(AppearanceStepper.stepped(from: 0.7, toward: 0.7 + 0.1, step: 0.1, in: spacing) == 0.8)
        #expect(AppearanceStepper.stepped(from: 0.8, toward: 0.8 - 0.1, step: 0.1, in: spacing) == 0.7)
        #expect(AppearanceStepper.stepped(from: 0.45, toward: 0.45 + 0.05, step: 0.05, in: spacing) == 0.5)
        #expect(AppearanceStepper.stepped(from: 0.45, toward: 0.45 - 0.05, step: 0.05, in: spacing) == 0.4)
        #expect(AppearanceStepper.stepped(from: 19, toward: 20, step: 1, in: 10...40) == 20)
        #expect(AppearanceStepper.stepped(from: 20, toward: 18, step: 2, in: 0...60) == 18)
    }

    @Test func theRangeHoldsTheResult() {
        #expect(AppearanceStepper.stepped(from: 0.05, toward: -0.05, step: 0.1, in: spacing) == 0)
        #expect(AppearanceStepper.stepped(from: 1.95, toward: 2.05, step: 0.1, in: spacing) == 2)
    }
}
