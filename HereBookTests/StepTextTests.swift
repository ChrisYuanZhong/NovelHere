import Foundation
import Testing
import TTSPlanning
import UIKit
@testable import HereBook

/// How a skip step reads and looks (requests-9): its distance on Skip Steps, the Siri
/// Shortcuts page and the full player's VoiceOver labels, and the full player's symbols.
struct StepTextTests {
    @Test func theDistanceNamesAmountAndUnit() {
        // The English plurals; the test host runs in the simulator's language.
        guard Bundle.main.preferredLocalizations.first == "en" else { return }
        #expect(SkipStep(amount: 30, unit: .second).distance == "30 seconds")
        #expect(SkipStep(amount: 1, unit: .second).distance == "1 second")
        #expect(SkipStep(amount: 1, unit: .minute).distance == "1 minute")
        #expect(SkipStep(amount: 5, unit: .minute, kind: .bigSkip).distance == "5 minutes")
        #expect(SkipStep(amount: 2, unit: .sentence).distance == "2 sentences")
        #expect(SkipStep(amount: 1, unit: .sentence).distance == "1 sentence")
        #expect(SkipStep(amount: 3, unit: .paragraph).distance == "3 paragraphs")
        #expect(SkipStep(amount: 100, unit: .character).distance == "100 characters")
    }

    /// The numbered symbol only for the seconds SF Symbols draws; a minute is `.60`.
    @Test func theSymbolShowsTheSecondsSFSymbolsDraws() {
        #expect(SkipStep(amount: 30, unit: .second).symbol(.backward) == "gobackward.30")
        #expect(SkipStep(amount: 30, unit: .second).symbol(.forward) == "goforward.30")
        #expect(SkipStep(amount: 1, unit: .minute).symbol(.backward) == "gobackward.60")
        #expect(SkipStep(amount: 90, unit: .second).symbol(.forward) == "goforward.90")
        #expect(SkipStep(amount: 15, unit: .second).symbol(.backward) == "gobackward.15")
        #expect(SkipStep(amount: 20, unit: .second).symbol(.backward) == "gobackward")
        #expect(SkipStep(amount: 2, unit: .minute).symbol(.forward) == "goforward")
        #expect(SkipStep(amount: 2, unit: .sentence).symbol(.backward) == "gobackward")
        #expect(SkipStep(amount: 1, unit: .paragraph).symbol(.forward) == "goforward")
    }

    /// Every symbol the player can show exists in SF Symbols.
    @Test func everyNumberedSymbolExists() {
        for seconds in SkipStep.numberedSymbolSeconds.sorted() {
            for name in ["gobackward.\(seconds)", "goforward.\(seconds)"] {
                #expect(UIImage(systemName: name) != nil, "\(name)")
            }
        }
        #expect(UIImage(systemName: "gobackward") != nil)
        #expect(UIImage(systemName: "goforward") != nil)
    }
}
