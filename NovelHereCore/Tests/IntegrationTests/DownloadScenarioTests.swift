import CoreModel
import Foundation
import Testing
import TTSConfig
import TTSControl
import TTSPlanning

// design-3 §12 `DownloadScenarioTests`: a buffering job (a download) through the real gate,
// planner, limiter and ledger (`ListeningRig.startJob`): a 15 h job's wall time against the
// estimate, the losses of a flapping link during a job, and playback of another book while
// the job runs. Set NH_SIM_REPORT=1 to print the figures.

private func report(_ name: String, _ figures: @autoclosure () -> String) {
    guard ProcessInfo.processInfo.environment["NH_SIM_REPORT"] != nil else { return }
    print("[scenario] \(name): \(figures())")
}

@Suite struct DownloadScenarioTests {
    /// 15 hours of Chinese at 0.2 s a character.
    static let fifteenHours = Int(15 * 3600 / SynthesisSeeds.audioSecondsPerCharacter)

    /// A simulated 15 h job at 1,000 per request with nothing playing completes within the
    /// sheet's estimate (`DownloadEstimate.downloadSeconds`) ± 20%, with at most 18 starts
    /// (12 of them downloads) in any 60 s, and everything bought once.
    @Test func aFifteenHourJobFinishesInTheEstimatedTime() async {
        var options = ListeningRig.Options()
        options.listens = false
        options.step = 0.5
        let rig = ListeningRig(options: options)
        rig.startJob(characters: Self.fifteenHours, userSize: 1000)
        await rig.run(until: 3 * 3600)
        guard let job = rig.job, let covered = job.coveredAt else {
            Issue.record("not finished: \(rig.summary)")
            return
        }
        let requests = rig.texts.count { $0.isJob }
        let estimate = DownloadEstimate.downloadSeconds(requests: requests, requestSize: 1000, isAudioPlaying: false)
        let took = covered - job.startedAt
        report("15 h job at 1,000", "took \(Int(took)) s for \(requests) requests, estimate \(Int(estimate)) s; \(rig.summary)")
        #expect(abs(took - estimate) <= 0.2 * estimate, "took \(took) s, estimate \(estimate) s")
        #expect(rig.texts.allSatisfy { $0.isJob && $0.characters <= 1000 + RequestSize.longestSentenceCharacters })
        let downloadStartsPerMinute = rig.texts.indices.map { first in
            rig.texts[first...].prefix { $0.time - rig.texts[first].time < 60 }.count
        }.max() ?? 0
        #expect(downloadStartsPerMinute <= 12)
        // Every sentence of the range is stored, none of them twice.
        #expect(job.range.allSatisfy { job.sentences[$0].isSkipped || job.coverage.isCovered($0) })
        let bought = job.pieces.reduce(0) { $0 + $1.sentences.count }
        #expect(bought == job.range.count { !job.sentences[$0].isSkipped })
        await rig.expectInvariants()
    }

    /// PLAN 12's "20 s up / 40 s down" during a job, listener and job together: rule 6's
    /// governor keeps the losses of the hour within its strict threshold plus twice its
    /// largest piece, the one that crosses it and strict mode's small ones after it, one in
    /// 5 minutes at most (measured: 4,076 counted in 15 losses, the largest a cut
    /// 1,000-character job piece of 1,017, the strict ones 90 to 130; the same losses counted
    /// 7,342 when each Chinese character counted twice, before decision 98, and the bound was
    /// the threshold plus one piece; playback alone loses under 1,500). The job's share of the link
    /// costs playback some on-device voice there (measured 848 s in the hour with nothing of
    /// a broken transfer kept, decision 81; 326 s in builds before it, which kept a part of
    /// one, when playback also had 2,659 s of cloud audio instead of 2,120 s).
    @Test func aFlappingLinkDuringAJobKeepsTheLossesInTheFigures() async {
        let warmUp: TimeInterval = 300
        var link = LinkScript()
        link.works = { $0 < warmUp || ($0 - warmUp).truncatingRemainder(dividingBy: 60) < 20 }
        let rig = ListeningRig(link: link)
        rig.startJob(characters: Self.fifteenHours, userSize: 1000)
        await rig.run(until: warmUp + 3600)
        let lost = rig.lost(from: warmUp, to: warmUp + 3600)
        report("20 s up / 40 s down with a job, 1 h", "\(rig.summary(from: warmUp, to: warmUp + 3600)); "
            + "job audio \(Int(rig.jobDeliveries.reduce(0) { $0 + $1.audioSeconds })) s; largest loss "
            + "\(rig.losses.map(\.counted).max() ?? 0); on-device voice \(rig.localVoiceSeconds) s")
        let largest = rig.losses.map(\.counted).max() ?? 0
        #expect(lost <= RetryDefaults.strictAboveLostCounted + 2 * largest)
        #expect(largest <= 1000 + RequestSize.longestSentenceCharacters + 100)
        // The job never takes playback's place: playback gets most of its hour from the cloud.
        #expect(rig.cloudAudio(from: warmUp, to: warmUp + 3600) >= 0.55 * 3600)
        #expect(rig.jobDeliveries.reduce(0) { $0 + $1.audioSeconds } > 0)
        await rig.expectInvariants()
    }

    /// Playback of another book while a job runs never waits on a download slot for more
    /// than 5 s, and never runs out (design-3 §6.2: the job only gets what playback leaves).
    @Test func playbackOfAnotherBookNeverWaitsOnTheJob() async {
        let rig = ListeningRig()
        rig.at(60) { $0.startJob(characters: Self.fifteenHours, userSize: 1000) }
        await rig.run(until: 3600)
        report("playback during a job, 1 h", "longest playback wait \(rig.longestPlaybackWait) s; job requests "
            + "\(rig.texts.count { $0.isJob }); \(rig.summary)")
        #expect(rig.longestPlaybackWait <= 5)
        #expect(rig.underruns.isEmpty)
        #expect(rig.localVoiceSeconds == 0)
        #expect(rig.texts.contains { $0.isJob })
        #expect(rig.windowRefusals.isEmpty)
        await rig.expectInvariants()
    }
}
