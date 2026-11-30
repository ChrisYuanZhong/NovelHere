import CoreModel
import Foundation
import Testing
@testable import ListeningShared

/// design-2 §2.2–2.4, §8.3: the ramp, the trace and the config revision in the demand.
@Suite struct ListeningDemandRampTests {
    let anchor = SentencePosition(chapterIndex: 3, sentenceIndex: 12)

    @Test func stepSizesByKind() {
        #expect(Ramp.start(anchor: anchor).stepCharacters(firstRequestSize: 100, laterRequestSize: 1_000) == [100, 1_000])
        #expect(Ramp.seek(anchor: anchor).stepCharacters(firstRequestSize: 100, laterRequestSize: 1_000) == [100])
        #expect(Ramp.retune(anchor: anchor, cutDone: false).stepCharacters(firstRequestSize: 100, laterRequestSize: 1_000)
            == [RetuneDefaults.firstStepCharacters, 100, 1_000])
        // The first size never exceeds the later size.
        #expect(Ramp.start(anchor: anchor).stepCharacters(firstRequestSize: 500, laterRequestSize: 300) == [300, 300])
        #expect(Ramp.retune(anchor: anchor, cutDone: true).stepCharacters(firstRequestSize: 10, laterRequestSize: 50) == [10, 10, 50])
        #expect(Ramp.seek(anchor: anchor).stepCharacters(firstRequestSize: 0, laterRequestSize: -5) == [1])
    }

    @Test func theCut() {
        let pending = Ramp.retune(anchor: anchor, cutDone: false)
        #expect(pending.isRetune && !pending.cutDone)
        #expect(pending.afterCut == Ramp.retune(anchor: anchor, cutDone: true))
        #expect(pending.afterCut.cutDone)
        #expect(Ramp.start(anchor: anchor).cutDone && !Ramp.start(anchor: anchor).isRetune)
        #expect(Ramp.seek(anchor: anchor).afterCut == Ramp.seek(anchor: anchor))
        #expect(pending.anchor == anchor)
    }

    @Test func theDemandCarriesTheRampTheTraceAndTheRevision() {
        let plain = ListeningDemand(bookID: "b", playhead: anchor, activity: .playing)
        #expect(plain.ramp == nil && plain.trace == nil && plain.configRevision == 0)
        let trace = DemandTrace(id: 7, startedAt: 12.5)
        let demand = ListeningDemand(
            bookID: "b", playhead: anchor, activity: .playing, rate: 1.5, ramp: .retune(anchor: anchor, cutDone: false),
            trace: trace, configRevision: 3)
        #expect(demand.ramp?.kind == .retune(cutDone: false))
        #expect(demand.trace == trace)
        #expect(demand.configRevision == 3)
        #expect(demand != plain)
        #expect(ListeningDemand.idle.ramp == nil)
    }
}
