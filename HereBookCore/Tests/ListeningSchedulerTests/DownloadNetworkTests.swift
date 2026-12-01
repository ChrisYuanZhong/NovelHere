import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSConfig
import TTSControl
import TTSPlanning
@testable import ListeningScheduler

// design-3 §6.3, §6.6 through the real scheduler: a download and the network. No path or a
// satellite path sends nothing, not even a check; a path without internet is checked on the
// relaxed cadence (every 5 s in the background under a task); recovery climbs the ladder; a
// download keeps to its own network allowance; the stop flag stops every new request.

@Suite struct DownloadNetworkTests {
    static func times(of checks: [ScriptedProbe.Check]) -> [TimeInterval] { checks.map(\.at) }

    static func gaps(_ times: [TimeInterval]) -> [TimeInterval] {
        zip(times, times.dropFirst()).map { ($1 - $0).rounded() }
    }

    /// design-3 §12: 3 minutes with no path: zero requests of any kind ("Waiting for
    /// internet"). Then the path returns: a check at once, one piece of at most 80
    /// characters, then the ladder 80 -> 150 -> 300 at one request in flight.
    @Test func noPathSendsNothingThenTheLadderClimbsBack() async throws {
        let harness = try SchedulerHarness(path: .noPath)
        defer { harness.removeFiles() }
        let recorder = DownloadEventRecorder()
        await harness.start()
        await recorder.start(harness.scheduler)
        let demand = harness.downloadDemand(end: try await harness.position(after: 60))
        await harness.setDownload(demand)
        for _ in 0..<36 { await harness.advance(by: 5) }
        #expect(harness.requests.isEmpty)
        #expect(harness.checks.isEmpty)
        #expect(recorder.lastWait == .offline)

        await harness.report(.wifi)
        #expect(harness.checks.count == 1)
        var first = 0
        var inFlightAtSend: [Int] = []
        await harness.answerDownloads(from: &first, until: harness.clock.now() + 600) { index, request in
            inFlightAtSend.append(harness.requests.count - index)
            return Responses.whole(SchedulerHarness.audio(for: request), chunks: 3)
        }
        try #require(harness.requests.count >= 3)
        let sentences = try await harness.sentences()
        for (index, cap) in [80, 150, 300].enumerated() {
            let piece = try #require(harness.piecesByRequest[index])
            let characters = piece.range.reduce(0) { $0 + sentences[$1].characterCount }
            #expect(characters <= cap || piece.range.count == 1, "request \(index): \(characters)")
        }
        #expect(inFlightAtSend.prefix(3).allSatisfy { $0 == 1 })
        #expect(recorder.events.contains { if case .running = $0 { true } else { false } })
        #expect(harness.noSentenceBoughtTwice())
    }

    /// design-3 §12: a path but no internet for a long while: no text, and checks on the
    /// relaxed cadence (30 s, then 60 s after 10 minutes).
    @Test func aPathWithoutInternetIsCheckedOnTheRelaxedCadence() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        harness.probe.answer { _ in .timedOut }
        let recorder = DownloadEventRecorder()
        await harness.start()
        await recorder.start(harness.scheduler)
        await harness.setDownload(harness.downloadDemand(end: try await harness.position(after: 40)))
        for _ in 0..<780 { await harness.advance(by: 1) }
        #expect(harness.requests.isEmpty)
        #expect(recorder.lastWait == .offline)
        let start = try #require(harness.checks.first?.at)
        let gaps = Self.gaps(Self.times(of: harness.checks))
        let early = zip(harness.checks.dropFirst(), gaps).filter { $0.0.at - start < 600 }.map(\.1)
        let late = zip(harness.checks.dropFirst(), gaps).filter { $0.0.at - start > 660 }.map(\.1)
        #expect(!early.isEmpty && early.allSatisfy { $0 == 30 }, "\(gaps)")
        #expect(!late.isEmpty && late.allSatisfy { $0 == 60 }, "\(gaps)")
    }

    /// design-3 §6.3: in the background with a task attached and nothing playing, failed
    /// checks repeat every 5 s; in the foreground the relaxed cadence stands.
    @Test func underABackgroundTaskFailedChecksRepeatEveryFiveSeconds() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        harness.probe.answer { _ in .timedOut }
        await harness.start()
        let end = try await harness.position(after: 40)
        await harness.setDownload(harness.downloadDemand(end: end, taskAttached: true, inBackground: true))
        for _ in 0..<60 { await harness.advance(by: 1) }
        let background = Self.gaps(Self.times(of: harness.checks))
        #expect(background.count >= 10 && background.allSatisfy { $0 == 5 }, "\(background)")
        #expect(harness.requests.isEmpty)

        let before = harness.checks.count
        await harness.setDownload(harness.downloadDemand(end: end, taskAttached: true, inBackground: false))
        for _ in 0..<120 { await harness.advance(by: 1) }
        let foreground = Self.gaps(Self.times(of: Array(harness.checks.dropFirst(before - 1))))
        #expect(foreground.dropFirst().allSatisfy { $0 >= 30 }, "\(foreground)")
    }

    /// design-3 §6.3: a cut response is salvaged to its last sure sentence; what was kept is
    /// never bought again.
    @Test func aCutResponseIsSalvagedAndOnlyTheRestIsBoughtAgain() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        let demand = harness.downloadDemand(end: try await harness.position(after: 40))
        await harness.setDownload(demand)
        await harness.notePieces()
        let sent = harness.requests.count
        let audio = SchedulerHarness.audio(for: harness.requests[0].request)
        harness.provider.deliver(Responses.cut(audio.prefix(audio.count * 3 / 4)), to: 0)
        for index in 1..<sent {
            harness.provider.deliver(Responses.whole(SchedulerHarness.audio(for: harness.requests[index].request)), to: index)
        }
        await harness.settle()
        let sentences = try await harness.sentences()
        let coverage = try #require(try await harness.store.storedAudio(
            bookID: TestBook.id, chapterIndex: 0, fingerprints: [demand.voice.fingerprint], sentences: sentences
        )[demand.voice.fingerprint]?.coverage)
        let kept = Set(sentences.indices.filter { coverage.isCovered($0) })
        var first = sent
        await harness.answerDownloads(from: &first, until: harness.clock.now() + 900)
        let later = harness.piecesByRequest.filter { $0.key >= sent }.flatMap { Array($0.value.range) }
        #expect(kept.isDisjoint(with: later))
        #expect(try await DownloadSchedulingTests.stored(harness, through: 40, fingerprint: demand.voice.fingerprint))
    }

    /// design-3 §6.3: careful mode (losses in the rolling hour) pauses the download until
    /// the mode ends by the rolling hour ("The connection is unreliable").
    @Test func carefulModePausesTheDownloadUntilTheHourClears() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        try harness.database.usage.saveLossRecord(
            [RecordedLoss(date: harness.dates.now().addingTimeInterval(-60), counted: 3_500)], keyFingerprint: "fp-a")
        let recorder = DownloadEventRecorder()
        await harness.start()
        await recorder.start(harness.scheduler)
        await harness.setDownload(harness.downloadDemand(end: try await harness.position(after: 40)))
        await harness.advance(by: 60)
        #expect(harness.requests.isEmpty)
        #expect(recorder.lastWait == .unreliable)
        let wake = recorder.events.compactMap { if case .waiting(_, .unreliable, let at) = $0 { at } else { nil } }.last
        #expect(wake.map { $0 > harness.clock.now() } == true)
        if let wake { await harness.advance(to: wake + 1) }
        await harness.advance(by: 5)
        #expect(!harness.requests.isEmpty)
    }

    /// design-3 §6.1, §6.6: Wi-Fi only on an expensive path sends nothing ("Waiting for
    /// Wi-Fi"); a download that allows cellular data sends with `allowsExpensive`.
    @Test func aDownloadKeepsToItsOwnCellularChoice() async throws {
        let harness = try SchedulerHarness(path: .cellular)
        defer { harness.removeFiles() }
        let recorder = DownloadEventRecorder()
        await harness.start()
        await recorder.start(harness.scheduler)
        let end = try await harness.position(after: 40)
        await harness.setDownload(harness.downloadDemand(end: end, allowsCellular: false))
        await harness.advance(by: 60)
        #expect(harness.requests.isEmpty)
        #expect(harness.checks.isEmpty)
        #expect(recorder.lastWait == .wifi)

        await harness.setDownload(harness.downloadDemand(id: DownloadID(rawValue: "cellular"), end: end, allowsCellular: true))
        await harness.advance(by: 1)
        let request = try #require(harness.requests.first?.request)
        #expect(request.network.allowsCellular && request.network.allowsExpensive && request.network.allowsConstrained)
    }

    /// design-3 §6.3: Low Data Mode doesn't stop a download: its requests go with
    /// `allowsConstrained`.
    @Test func lowDataModeStillSendsDownloadRequests() async throws {
        var constrained = NetworkPathReport.wifi
        constrained.isConstrained = true
        let harness = try SchedulerHarness(path: constrained)
        defer { harness.removeFiles() }
        await harness.start()
        await harness.setDownload(harness.downloadDemand(end: try await harness.position(after: 40)))
        let request = try #require(harness.requests.first?.request)
        #expect(request.network.allowsConstrained)
        #expect(!request.network.allowsExpensive)
    }

    /// design-3 §6.6: consent withdrawn reaches the scheduler as an empty roster: nothing
    /// is sent ("Cloud voices are off").
    @Test func withConsentWithdrawnNothingIsSent() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        let recorder = DownloadEventRecorder()
        await harness.start([])
        await recorder.start(harness.scheduler)
        await harness.setDownload(harness.downloadDemand(end: try await harness.position(after: 40)))
        await harness.advance(by: 120)
        #expect(harness.requests.isEmpty)
        #expect(harness.checks.isEmpty)
        #expect(recorder.lastWait == .consentWithdrawn)
    }

    /// design-3 §6.3, C15: a satellite-only path sends nothing, not even a check, and
    /// playback counts the cloud as unable to play; also where the gate treats "no path"
    /// as unproven (the simulator).
    @Test func aSatellitePathSendsNothingNotEvenACheck() async throws {
        let satellite = NetworkPathReport(path: .none, isUltraConstrained: true)
        for treatsNoPathAsDegraded in [false, true] {
            var policy = CloudGate<String>.Policy()
            policy.treatNoPathAsDegraded = treatsNoPathAsDegraded
            let harness = try SchedulerHarness(path: satellite, gatePolicy: policy)
            defer { harness.removeFiles() }
            let recorder = DownloadEventRecorder()
            await harness.start()
            await recorder.start(harness.scheduler)
            await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
            await harness.trigger(.playbackCommand(startsPlayback: true))
            await harness.setDownload(harness.downloadDemand(
                start: TextPosition(chapterIndex: 1, utf16Offset: 0), end: try await harness.endOfChapter(1)))
            for _ in 0..<12 { await harness.advance(by: 10) }
            #expect(harness.requests.isEmpty)
            #expect(harness.checks.isEmpty)
            #expect(recorder.lastWait == .satellite)
            let link = await harness.link()
            #expect(link.path == .satelliteOnly)
            #expect(!link.cloudCanPlay())
        }
    }

    /// design-3 §5.3: once the stop flag is raised no download request starts, even in the
    /// same planning round; clearing it lets the download go on.
    @Test func theStopFlagStopsEveryNewDownloadRequest() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        harness.stopFlag.raise()
        await harness.setDownload(harness.downloadDemand(end: try await harness.position(after: 40)))
        await harness.advance(by: 30)
        #expect(harness.requests.isEmpty)
        harness.stopFlag.clear()
        await harness.advance(by: 1)
        let sent = harness.requests.count
        #expect(sent >= 1)
        // Raised while requests are in flight: their settlement plans nothing new.
        harness.stopFlag.raise()
        for index in 0..<sent {
            harness.provider.deliver(Responses.whole(SchedulerHarness.audio(for: harness.requests[index].request)), to: index)
        }
        await harness.settle()
        await harness.advance(by: 30)
        #expect(harness.requests.count == sent)
    }

    /// The gate's reasons as the record shows them (design-3 §6.6).
    @Test func gateReasonsMapToTheRecordsWaits() {
        #expect(SynthesisScheduler.downloadWait(for: .offline, wakeAt: nil) == .offline)
        #expect(SynthesisScheduler.downloadWait(for: .waitingForCheck, wakeAt: 10) == .offline)
        #expect(SynthesisScheduler.downloadWait(for: .cooldown, wakeAt: 10) == .rateLimited)
        #expect(SynthesisScheduler.downloadWait(for: .quotaSchedule, wakeAt: 10) == .quota)
        #expect(SynthesisScheduler.downloadWait(for: .waitingForUser, wakeAt: nil) == .rejected)
        #expect(SynthesisScheduler.downloadWait(for: .downloadsPaused, wakeAt: 10) == .unreliable)
        #expect(SynthesisScheduler.downloadWait(for: .downloadsPaused, wakeAt: nil) == .listeningFirst)
        #expect(SynthesisScheduler.downloadWait(for: .lossBackoff, wakeAt: 10) == .unreliable)
        #expect(SynthesisScheduler.downloadWait(for: .serverBackoff, wakeAt: 10) == .unreliable)
        #expect(SynthesisScheduler.downloadWait(for: .governor, wakeAt: 10) == .unreliable)
        #expect(SynthesisScheduler.downloadWait(for: .textInFlight, wakeAt: nil) == nil)
        #expect(SynthesisScheduler.downloadWait(for: .checkInFlight, wakeAt: nil) == nil)
        #expect(CheckSchedule.cadence(for: AudioDemand(
            isPlaying: false, bufferedSeconds: .infinity, bufferAtTarget: true, hasUnfinishedBufferingJob: true,
            runsUnderBackgroundTask: true)) == .background)
        #expect(CheckSchedule.interval(elapsed: 900, cadence: .background) == 5)
    }
}
