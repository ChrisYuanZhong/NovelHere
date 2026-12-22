import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import Storage
import Testing
import TTSControl
import TTSPlanning
@testable import Listening
@testable import ListeningCoordinator
@testable import ListeningScheduler

/// Settings reach whoever they steer (PLAN 6), the usage meter counts what the ledger
/// counted (PLAN 6.6), and the diagnostics export holds neither key nor book text (PLAN 12).
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct SettingsAndUsageTests {
    @Test func aSavedSettingSteersTheSchedulerAndTheCoordinatorAtOnce() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        var values = rig.services.settings().makeAsyncIterator()
        #expect(await values.next(isolation: #isolation) == ListeningSettingsValues())

        let buffer = BufferSettings(aheadMinutes: 30, behind: .keepAll)
        try await rig.services.update(ListeningSettings.buffer, to: buffer)
        try await rig.services.update(ListeningSettings.downloadsOnWiFiOnly, to: false)
        try await rig.services.update(ListeningSettings.onDeviceSpeed, to: 1.5)
        try await rig.services.update(ListeningSettings.localVoiceGrace, to: .never)
        #expect(await rig.services.scheduler.settings == SchedulerSettings(buffer: buffer, downloadsOnWiFiOnly: false))
        let preferences = rig.services.coordinator.preferences
        #expect(preferences.speeds.onDevice == 1.5)
        #expect(preferences.localVoiceGrace == .never)
        // When You Play or Jump (decision 84) is its own setting: 10 s until it is set.
        #expect(preferences.playStartGrace == .seconds10)
        // Each setting is observed on its own: they arrive in any order.
        let seen = await ConfigListTests.next(of: &values) {
            $0.onDeviceSpeed == 1.5 && $0.localVoiceGrace == .never && $0.buffer == buffer && !$0.downloadsOnWiFiOnly
                && $0.playStartGrace == .seconds10
        }
        #expect(seen != nil)
        try await rig.services.update(ListeningSettings.playStartGrace, to: .seconds30)
        #expect(rig.services.coordinator.preferences.playStartGrace == .seconds30)
        #expect(rig.services.coordinator.preferences.localVoiceGrace == .never)
        #expect(await ConfigListTests.next(of: &values) { $0.playStartGrace == .seconds30 && $0.localVoiceGrace == .never } != nil)

        // A write made elsewhere reaches them through the observation.
        try await rig.database.settings.set(false, for: ListeningSettings.speaksChapterTitles)
        for _ in 0..<200 where rig.services.coordinator.preferences.speaksChapterTitles {
            await rig.settle()
        }
        #expect(rig.services.coordinator.preferences.speaksChapterTitles == false)

        // And the next launch starts with them.
        let next = rig.relaunched()
        try await next.launch()
        #expect(next.services.coordinator.preferences.speeds.onDevice == 1.5)
        #expect(next.services.coordinator.preferences.playStartGrace == .seconds30)
        #expect(next.services.coordinator.preferences.localVoiceGrace == .never)
        #expect(await next.services.scheduler.settings.buffer == buffer)
    }

    /// A speed set by a remote command is kept as the current voice's (requests-6 decision
    /// 49; with no cloud voice, the on-device voice's): another setting saved later does not
    /// set it back, and the next launch starts with it.
    @Test func aRemoteSpeedChangeIsKept() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        await rig.services.handle(.remoteCommand(.changePlaybackRate(2)))
        for _ in 0..<200 where try await rig.database.settings.value(for: ListeningSettings.onDeviceSpeed) != 2 {
            await rig.settle()
        }
        #expect(try await rig.database.settings.value(for: ListeningSettings.onDeviceSpeed) == 2)
        try await rig.services.update(ListeningSettings.localVoiceGrace, to: .seconds10)
        #expect(rig.services.coordinator.preferences.speeds.onDevice == 2)
        #expect(rig.services.coordinator.preferences.localVoiceGrace == .seconds10)

        let next = rig.relaunched()
        try await next.launch()
        #expect(next.services.coordinator.preferences.speeds.onDevice == 2)
    }

    /// The lock screen's speed while a cloud voice is current is that voice's: written to
    /// its config row alone (one column), never to the on-device speed or another config.
    @Test func aLockScreenSpeedIsKeptInTheCurrentConfigsRowOnly() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        try await rig.importConfig(id: "second")
        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(for: 5)
        #expect(rig.snapshot.speedVoice == .cloud(configID: TestContent.configID))

        await rig.services.handle(.remoteCommand(.changePlaybackRate(1.5)))
        for _ in 0..<200 where try await rig.database.cloudConfigs.config(id: TestContent.configID)?.speed != 1.5 {
            await rig.settle()
        }
        #expect(try await rig.database.cloudConfigs.config(id: TestContent.configID)?.speed == 1.5)
        #expect(try await rig.database.cloudConfigs.config(id: "second")?.speed == nil)
        #expect(try await rig.database.settings.value(for: ListeningSettings.onDeviceSpeed) == 1)
        #expect(rig.snapshot.rate == 1.5)
        // Another setting saved later keeps it.
        try await rig.services.update(ListeningSettings.localVoiceGrace, to: .seconds10)
        await rig.settle()
        #expect(rig.services.coordinator.preferences.speeds.speed(ofConfig: TestContent.configID) == 1.5)
        #expect(rig.services.coordinator.preferences.speeds.speed(ofConfig: "second") == 1)
    }

    /// The user sets 2x while a command holds the coordinator's gate (`play`, waiting for
    /// the audio session): the push's `apply` waits for the gate, and the command's snapshot
    /// still says 1x. That snapshot is not taken for a remote speed change saved over the
    /// user's 2x (review probe: it was, in 3 runs of 3).
    @Test func aSpeedSetWhileACommandRunsIsNotSetBack() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        let session = GatedSession()
        var environment = rig.environment
        environment.session = session
        let services = try await NovelHereServices.launch(environment)
        let book = try await Self.importBook(into: services)
        try await services.coordinator.open(bookID: book.id, at: .bookStart)
        await Self.settle(services)

        session.close()
        let play = Task { try await services.coordinator.play() }
        await Self.waitUntil { session.waiting == 1 }
        #expect(session.waiting == 1)
        let update = Task { try await services.update(ListeningSettings.onDeviceSpeed, to: 2.0) }
        await Self.waitUntil { services.appliedSpeeds.pending?.onDevice == 2.0 }
        // 2x is saved and handed to the push; the coordinator's `apply` waits for `play`.
        #expect(try await services.database.settings.value(for: ListeningSettings.onDeviceSpeed) == 2.0)
        #expect(services.appliedSpeeds.settled.onDevice == 1.0)
        #expect(services.appliedSpeeds.pending?.onDevice == 2.0)
        session.open()
        _ = try await play.value
        try await update.value
        for _ in 0..<50 {
            await Self.settle(services)
            try await Task.sleep(for: .milliseconds(2))
        }

        #expect(try await services.database.settings.value(for: ListeningSettings.onDeviceSpeed) == 2.0)
        #expect(services.coordinator.preferences.speeds.onDevice == 2.0)
    }

    /// Control for the test above: the same calls one after the other keep 2x.
    @Test func aSpeedSetWithNothingRunningIsKept() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        var environment = rig.environment
        environment.session = GatedSession()
        let services = try await NovelHereServices.launch(environment)
        let book = try await Self.importBook(into: services)
        try await services.coordinator.open(bookID: book.id, at: .bookStart)
        await Self.settle(services)
        _ = try await services.coordinator.play()
        try await services.update(ListeningSettings.onDeviceSpeed, to: 2.0)
        for _ in 0..<50 {
            await Self.settle(services)
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(try await services.database.settings.value(for: ListeningSettings.onDeviceSpeed) == 2.0)
        #expect(services.coordinator.preferences.speeds.onDevice == 2.0)
    }

    /// The speed is synthesized, but it never travels in the configs (design-2 §1.3): a
    /// config's own speed (requests-6 decision 49) goes to the coordinator, whose demand
    /// carries it to the scheduler with its anchor. The pushed configs never carry a server
    /// rate, and the coordinator has the new speed.
    @Test func aConfigsSpeedReachesTheCoordinatorNotTheConfigs() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        #expect(rig.services.pushedConfigs?.first?.azure?.serverRate == nil)
        try await rig.database.cloudConfigs.setSpeed(1.5, id: TestContent.configID)
        await rig.services.pushConfigs()
        await rig.settle()
        #expect(rig.services.pushedConfigs?.first?.azure?.serverRate == nil)
        #expect(rig.services.coordinator.preferences.speeds.speed(ofConfig: TestContent.configID) == 1.5)
        try await rig.database.cloudConfigs.setSpeed(1, id: TestContent.configID)
        await rig.services.pushConfigs()
        await rig.settle()
        #expect(rig.services.pushedConfigs?.first?.azure?.serverRate == nil)
        #expect(rig.services.coordinator.preferences.speeds.speed(ofConfig: TestContent.configID) == 1)
    }

    /// The coordinator shows the speed a push brings before the push's `apply` has returned
    /// (it publishes inside the apply): that speed is the facade's, not a command's, and is
    /// not saved again (it could be older than the stored one by then).
    @Test func aSpeedBeingAppliedIsNotTakenForACommand() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        var preferences = rig.services.coordinator.preferences
        preferences.speeds = preferences.speeds.setting(2.0, for: .onDevice)
        rig.services.appliedSpeeds.pending = preferences.speeds
        await rig.services.coordinator.apply(preferences)
        await rig.services.keepSpeeds()
        await rig.settle()
        #expect(try await rig.database.settings.value(for: ListeningSettings.onDeviceSpeed) == 1.0)
    }

    static func importBook(into services: NovelHereServices) async throws -> BookRecord {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("nh-speed-\(UUID().uuidString).txt")
        try Data(TestContent.book.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        return try await services.importBook(from: file).book
    }

    static func settle(_ services: NovelHereServices) async {
        for _ in 0..<4 {
            for _ in 0..<40 { await Task.yield() }
            await services.scheduler.idle()
            await services.coordinator.settle()
        }
    }

    static func waitUntil(_ condition: () async -> Bool) async {
        for _ in 0..<2_000 where !(await condition()) {
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    /// One meter per key: two configs with one key share it; its figures are the ledger's,
    /// and once the voice was measured it says how many hours the rest of the allowance buys.
    @Test func theUsageMeterCountsWhatTheLedgerCounted() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        var meters = rig.services.usage().makeAsyncIterator()
        #expect(await meters.next(isolation: #isolation) == [])
        try await rig.importConfig()
        try await rig.importConfig(id: "same-key")
        let fingerprint = try #require(rig.secrets.secrets(for: SecretReference(configID: TestContent.configID))?.keyFingerprint)

        var meter = try #require(await ConfigListTests.next(of: &meters) { $0.first?.configIDs.count == 2 }?.first)
        #expect(meter.id == fingerprint)
        #expect(meter.configIDs == [TestContent.configID, "same-key"])
        #expect(meter.monthlyAllowance == ProviderLimitDefaults.monthlyAllowance)
        #expect(meter.totals == UsageTotals())
        #expect(meter.hoursLeft == nil)
        #expect(meter.period == UsagePeriod.containing(rig.dates.now(), resetDay: 1))

        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(for: 20)
        // A request still on its way when the run ends (sent late, or late under load) is
        // in `requests` but only pending in the ledger, and is answered only when the clock
        // moves (the meter never reached that sum: the 60 s time limit): move the clock
        // until every request sent is answered and committed.
        let ledger = try #require(await rig.services.scheduler.ledger(forKey: fingerprint))
        var counted = 0
        #expect(await rig.run(until: {
            counted = rig.cloud.requests.map(\.counted).reduce(0, +)
            let totals = await ledger.totals()
            return totals.pending == 0 && totals.committed == counted
        }, limit: 30))
        meter = try #require(await ConfigListTests.next(of: &meters) { $0.first?.totals.committed == counted }?.first)
        let hours = try #require(meter.hoursLeft)
        // About 0.2 s per character, two counted per character: tens of hours.
        #expect(hours > 5 && hours < 50)
        #expect(await ledger.totals() == meter.totals)

        // Hours of listening at the speed (design-2 §1.7) of the key's first config
        // (requests-6 decision 49): with nothing measured at 2×, the voice's 1× pace ÷ 2,
        // so half the hours for the same allowance.
        await rig.services.coordinator.pause()
        try await rig.database.cloudConfigs.setSpeed(2, id: TestContent.configID)
        let committed = meter.totals
        meter = try #require(await ConfigListTests.next(of: &meters) {
            $0.first?.totals == committed && $0.first?.hoursLeft != hours
        }?.first)
        let atDouble = try #require(meter.hoursLeft)
        #expect(abs(atDouble - hours / 2) < 0.01)

        // "Where am I" reads the same meter, at the voice's own speed too.
        await rig.settle()
        let status = try #require(await rig.services.readingStatus()?.usage)
        #expect(status.hoursLeft.map { abs($0 - atDouble) < 0.01 } == true)
    }

    /// Every member of `ListeningSettingsValues` has its row, once, in the one list that the
    /// load and the observation follow.
    @Test func everySettingHasItsRow() {
        let names = ListeningSettingsValues.fields.map(\.name)
        #expect(Set(names).count == names.count)
        #expect(names.count == Mirror(reflecting: ListeningSettingsValues()).children.count)
    }

    /// design-2 §3: a step keeps an amount per unit. Saved as the setting, the amounts of
    /// every unit reach the coordinator and come back from the settings and from a
    /// relaunch; switching the unit shows that unit's amount.
    @Test func perUnitStepAmountsTravelThroughTheSettings() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        var skip = SkipStep(.skip, unit: .second, amounts: [.second: 45, .sentence: 3])
        let steps = StepSettings(
            skip: skip, bigSkip: SkipStep(.bigSkip, unit: .minute),
            siriSkip: SkipStep(.siriSkip, unit: .paragraph, amounts: [.paragraph: 2]),
            siriBigSkip: SkipStep(.siriBigSkip, unit: .sentence, amounts: [.minute: 7]))
        try await rig.services.update(ListeningSettings.steps, to: steps)
        await rig.settle()
        #expect(rig.services.coordinator.preferences.steps == steps)
        var stream = rig.services.settings().makeAsyncIterator()
        #expect(await stream.next()?.steps == steps)
        skip.unit = .sentence
        #expect(skip.amount == 3)
        skip.unit = .paragraph
        #expect(skip.amount == 1)
        #expect(steps.bigSkip.amount == 1)
        #expect(steps.siriBigSkip.amount(in: .minute) == 7)

        let next = rig.relaunched()
        defer { next.removeFiles() }
        try await next.launch()
        #expect(next.services.coordinator.preferences.steps == steps)
        #expect(next.services.coordinator.preferences.steps.skip.amounts == [.second: 45, .sentence: 3])
    }

    @Test func theDiagnosticsExportHoldsNoKeyAndNoBookText() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(for: 10)
        await rig.services.handle(.enteredBackground)
        let text = String(decoding: try await rig.services.exportDiagnostics(), as: UTF8.self)
        let lines = text.split(separator: "\n")
        #expect(lines.count == (try await rig.database.diagnostics.count()))
        #expect(lines.contains { $0.contains(" request ") })
        #expect(!text.contains(TestContent.placeholderKey))
        for paragraph in TestContent.paragraphs {
            #expect(!text.contains(paragraph.prefix(6)))
        }
    }

    /// System events go to the coordinator (a remote command plays).
    @Test func systemEventsReachTheCoordinator() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        await rig.services.handle(.remoteCommand(.play))
        await rig.run(for: 1)
        #expect(rig.snapshot.state == .onDeviceVoice)
        await rig.services.handle(.remoteCommand(.pause))
        await rig.settle()
        #expect(rig.snapshot.state == .paused)
    }

    /// Resume After Short Interruptions (requests-8 decision 60): off by default, reaches the
    /// coordinator when turned on, and is kept for the next launch.
    @Test func resumeAfterShortInterruptionsIsSavedAndPushed() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        #expect(rig.services.coordinator.preferences.resumesAfterBriefInterruptions == false)

        try await rig.services.update(ListeningSettings.resumesAfterBriefInterruptions, to: true)
        #expect(rig.services.coordinator.preferences.resumesAfterBriefInterruptions)
        var values = rig.services.settings().makeAsyncIterator()
        let seen = await ConfigListTests.next(of: &values) { $0.resumesAfterBriefInterruptions }
        #expect(seen != nil)

        let next = rig.relaunched()
        defer { next.removeFiles() }
        try await next.launch()
        #expect(next.services.coordinator.preferences.resumesAfterBriefInterruptions)
    }

    /// Play with Other Apps and Book Volume (decision 151): off and unchanged by default, and
    /// both reach the coordinator and the next launch.
    @Test func playWithOtherAppsIsSavedAndPushed() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        #expect(rig.services.coordinator.preferences.playsWithOtherApps == false)
        #expect(rig.services.coordinator.preferences.bookVolume == 0)

        try await rig.services.update(ListeningSettings.playsWithOtherApps, to: true)
        try await rig.services.update(ListeningSettings.bookVolume, to: 4.5)
        #expect(rig.services.coordinator.preferences.playsWithOtherApps)
        #expect(rig.services.coordinator.preferences.bookVolume == 4.5)

        let next = rig.relaunched()
        defer { next.removeFiles() }
        try await next.launch()
        #expect(next.services.coordinator.preferences.playsWithOtherApps)
        #expect(next.services.coordinator.preferences.bookVolume == 4.5)
    }

    /// Count Only Listening Time (decision 119): off by default, reaches the coordinator when
    /// turned on, is mirrored to the screens and kept for the next launch.
    @Test func countOnlyListeningTimeIsSavedAndReachesTheCoordinator() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        #expect(rig.services.coordinator.preferences.sleepTimerCountsListeningOnly == false)

        try await rig.services.update(ListeningSettings.sleepTimerCountsListeningOnly, to: true)
        #expect(rig.services.coordinator.preferences.sleepTimerCountsListeningOnly)
        var values = rig.services.settings().makeAsyncIterator()
        let seen = await ConfigListTests.next(of: &values) { $0.sleepTimerCountsListeningOnly }
        #expect(seen != nil)

        let next = rig.relaunched()
        defer { next.removeFiles() }
        try await next.launch()
        #expect(next.services.coordinator.preferences.sleepTimerCountsListeningOnly)
    }

    /// Button Style (requests-10 decision 66): arrows by default, mirrored to the screens
    /// when changed, kept for the next launch; it steers nothing in the pipeline.
    @Test func stepButtonStyleIsSavedAndMirrored() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        var values = rig.services.settings().makeAsyncIterator()
        let first = await ConfigListTests.next(of: &values) { _ in true }
        #expect(first?.stepButtonStyle == .arrows)
        let preferences = rig.services.coordinator.preferences

        try await rig.services.update(ListeningSettings.stepButtonStyle, to: .circularArrows)
        let seen = await ConfigListTests.next(of: &values) { $0.stepButtonStyle == .circularArrows }
        #expect(seen != nil)
        #expect(rig.services.coordinator.preferences == preferences)

        let next = rig.relaunched()
        defer { next.removeFiles() }
        try await next.launch()
        var nextValues = next.services.settings().makeAsyncIterator()
        let kept = await ConfigListTests.next(of: &nextValues) { _ in true }
        #expect(kept?.stepButtonStyle == .circularArrows)
    }

    /// Show Sentence as Lyrics (decision 75): on by default, mirrored to the screens and
    /// pushed to the coordinator (Now Playing) when turned off, kept for the next launch.
    @Test func showSentenceAsLyricsIsSavedAndPushed() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        #expect(rig.services.coordinator.preferences.showsSentenceLyrics)
        var values = rig.services.settings().makeAsyncIterator()
        let first = await ConfigListTests.next(of: &values) { _ in true }
        #expect(first?.showsSentenceLyrics == true)

        try await rig.services.update(ListeningSettings.showsSentenceLyrics, to: false)
        #expect(rig.services.coordinator.preferences.showsSentenceLyrics == false)
        let seen = await ConfigListTests.next(of: &values) { !$0.showsSentenceLyrics }
        #expect(seen != nil)

        let next = rig.relaunched()
        defer { next.removeFiles() }
        try await next.launch()
        #expect(next.services.coordinator.preferences.showsSentenceLyrics == false)
    }

    /// Line Length (decision 75): 18 Chinese characters by default, the splitter's own
    /// default; a change reaches the coordinator and is kept for the next launch.
    @Test func lineLengthIsSavedAndPushed() async throws {
        #expect(ListeningSettings.lyricLineWidth.defaultValue == LyricLines.defaultWidth)
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        #expect(rig.services.coordinator.preferences.lyricLineWidth == LyricLines.defaultWidth)

        let wider = 24 * LyricLines.wideWidth
        try await rig.services.update(ListeningSettings.lyricLineWidth, to: wider)
        #expect(rig.services.coordinator.preferences.lyricLineWidth == wider)

        let next = rig.relaunched()
        defer { next.removeFiles() }
        try await next.launch()
        #expect(next.services.coordinator.preferences.lyricLineWidth == wider)
    }

    /// Play First (requests-6 decision 51: an order) reaches the scheduler and the
    /// coordinator; the download notifications reach the download runner; both are kept for
    /// the next launch.
    @Test func playFirstAndDownloadNotificationsAreSavedAndPushed() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        #expect(await rig.services.scheduler.settings.playFirstOrder == .default)
        #expect(rig.services.coordinator.preferences.playFirstOrder == .default)
        #expect(await rig.services.downloadRunner.notificationsEnabled)

        let order = PlayFirstOrder([.buffer, .downloads, .current])
        try await rig.services.update(ListeningSettings.playFirstOrder, to: order)
        try await rig.services.update(ListeningSettings.downloadNotifications, to: false)
        #expect(await rig.services.scheduler.settings.playFirstOrder == order)
        #expect(rig.services.coordinator.preferences.playFirstOrder == order)
        #expect(await rig.services.downloadRunner.notificationsEnabled == false)
        var values = rig.services.settings().makeAsyncIterator()
        let seen = await ConfigListTests.next(of: &values) { $0.playFirstOrder == order && !$0.downloadNotifications }
        #expect(seen != nil)

        let next = rig.relaunched()
        defer { next.removeFiles() }
        try await next.launch()
        #expect(await next.services.scheduler.settings.playFirstOrder == order)
        #expect(next.services.coordinator.preferences.playFirstOrder == order)
        #expect(await next.services.downloadRunner.notificationsEnabled == false)
    }
}
