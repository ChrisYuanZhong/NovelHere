import CoreModel
import Foundation
import Testing
@testable import ListeningShared

/// design-2 §2.2–2.4, §8.3: the ramp, the trace and the config revision in the demand.
@Suite struct ListeningDemandRampTests {
    let anchor = SentencePosition(chapterIndex: 3, sentenceIndex: 12)

    // The step sizes are computed in one place, `AheadPlanner.Ladder.steps(first:speed:)`
    // (AheadPlannerLadderTests.theStepSizes): `.start` and `.seek` buy the first size and
    // then the one grow-with-time ramp, `.retune` its step of 20 × the speed first.

    @Test func onlyARetuneIsARetune() {
        let retune = Ramp.retune(anchor: anchor)
        #expect(retune.isRetune)
        #expect(retune.anchor == anchor)
        #expect(!Ramp.start(anchor: anchor).isRetune)
        #expect(!Ramp.seek(anchor: anchor).isRetune)
    }

    @Test func theDemandCarriesTheRampTheTraceAndTheRevision() {
        let plain = ListeningDemand(bookID: "b", playhead: anchor, activity: .playing)
        #expect(plain.ramp == nil && plain.trace == nil && plain.configRevision == 0)
        let trace = DemandTrace(id: 7, startedAt: 12.5)
        let demand = ListeningDemand(
            bookID: "b", playhead: anchor, activity: .playing, rate: 1.5, ramp: .retune(anchor: anchor),
            trace: trace, configRevision: 3)
        #expect(demand.ramp?.kind == .retune)
        #expect(demand.trace == trace)
        #expect(demand.configRevision == 3)
        #expect(demand != plain)
        #expect(ListeningDemand.idle.ramp == nil)
    }
}
