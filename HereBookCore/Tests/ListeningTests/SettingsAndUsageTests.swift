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
        try await rig.services.update(ListeningSettings.playbackRate, to: 1.5)
        try await rig.services.update(ListeningSettings.localVoiceGrace, to: .never)
        #expect(await rig.services.scheduler.settings == SchedulerSettings(buffer: buffer, downloadsOnWiFiOnly: false))
        let preferences = rig.services.coordinator.preferences
        #expect(preferences.rate == 1.5)
        #expect(preferences.localVoiceGrace == .never)
        #expect(preferences.behind == .keepAll)
        // Each setting is observed on its own: they arrive in any order.
        let seen = await ConfigImportTests.next(of: &values) {
            $0.playbackRate == 1.5 && $0.localVoiceGrace == .never && $0.buffer == buffer && !$0.downloadsOnWiFiOnly
        }
        #expect(seen != nil)

        // A write made elsewhere reaches them through the observation.
        try await rig.database.settings.set(false, for: ListeningSettings.speaksChapterTitles)
        for _ in 0..<200 where rig.services.coordinator.preferences.speaksChapterTitles {
            await rig.settle()
        }
        #expect(rig.services.coordinator.preferences.speaksChapterTitles == false)

        // And the next launch starts with them.
        let next = rig.relaunched()
        try await next.launch()
        #expect(next.services.coordinator.preferences.rate == 1.5)
        #expect(await next.services.scheduler.settings.buffer == buffer)
    }

    /// A speed set by a remote command is kept as the setting: another setting saved later
    /// does not set it back, and the next launch starts with it.
    @Test func aRemoteSpeedChangeIsKept() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        await rig.services.handle(.remoteCommand(.changePlaybackRate(2)))
        for _ in 0..<200 where try await rig.database.settings.value(for: ListeningSettings.playbackRate) != 2 {
            await rig.settle()
        }
        #expect(try await rig.database.settings.value(for: ListeningSettings.playbackRate) == 2)
        try await rig.services.update(ListeningSettings.localVoiceGrace, to: .seconds10)
        #expect(rig.services.coordinator.preferences.rate == 2)
        #expect(rig.services.coordinator.preferences.localVoiceGrace == .seconds10)

        let next = rig.relaunched()
        try await next.launch()
        #expect(next.services.coordinator.preferences.rate == 2)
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
        let services = try await HereBookServices.launch(environment)
        let book = try await Self.importBook(into: services)
        try await services.coordinator.open(bookID: book.id, at: .bookStart)
        await Self.settle(services)

        session.close()
        let play = Task { try await services.coordinator.play() }
        await Self.waitUntil { session.waiting == 1 }
        #expect(session.waiting == 1)
        let update = Task { try await services.update(ListeningSettings.playbackRate, to: 2.0) }
        await Self.waitUntil { services.appliedRates.pending == 2.0 }
        // 2x is saved and handed to the push; the coordinator's `apply` waits for `play`.
        #expect(try await services.database.settings.value(for: ListeningSettings.playbackRate) == 2.0)
        #expect(services.appliedRates == AppliedRates(settled: 1.0, pending: 2.0))
        session.open()
        _ = try await play.value
        try await update.value
        for _ in 0..<50 {
            await Self.settle(services)
            try await Task.sleep(for: .milliseconds(2))
        }

        #expect(try await services.database.settings.value(for: ListeningSettings.playbackRate) == 2.0)
        #expect(services.coordinator.preferences.rate == 2.0)
    }

    /// Control for the test above: the same calls one after the other keep 2x.
    @Test func aSpeedSetWithNothingRunningIsKept() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        var environment = rig.environment
        environment.session = GatedSession()
        let services = try await HereBookServices.launch(environment)
        let book = try await Self.importBook(into: services)
        try await services.coordinator.open(bookID: book.id, at: .bookStart)
        await Self.settle(services)
        _ = try await services.coordinator.play()
        try await services.update(ListeningSettings.playbackRate, to: 2.0)
        for _ in 0..<50 {
            await Self.settle(services)
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(try await services.database.settings.value(for: ListeningSettings.playbackRate) == 2.0)
        #expect(services.coordinator.preferences.rate == 2.0)
    }

    /// The speed is synthesized, but it no longer travels in the configs (design-2 §1.3): a
    /// speed saved as the setting goes to the coordinator, whose demand carries it to the
    /// scheduler with its anchor. The pushed configs never carry a server rate, and the
    /// coordinator has the new speed.
    @Test func aSpeedSavedAsTheSettingReachesTheCoordinatorNotTheConfigs() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        #expect(rig.services.pushedConfigs?.first?.azure?.serverRate == nil)
        try await rig.services.update(ListeningSettings.playbackRate, to: 1.5)
        await rig.settle()
        #expect(rig.services.pushedConfigs?.first?.azure?.serverRate == nil)
        #expect(rig.services.coordinator.preferences.rate == 1.5)
        try await rig.services.update(ListeningSettings.playbackRate, to: 1)
        await rig.settle()
        #expect(rig.services.pushedConfigs?.first?.azure?.serverRate == nil)
        #expect(rig.services.coordinator.preferences.rate == 1)
    }

    /// The coordinator shows the speed a push brings before the push's `apply` has returned
    /// (it publishes inside the apply): that speed is the facade's, not a command's, and is
    /// not saved again (it could be older than the stored one by then).
    @Test func aSpeedBeingAppliedIsNotTakenForACommand() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        rig.services.appliedRates.pending = 2.0
        var preferences = rig.services.coordinator.preferences
        preferences.rate = 2.0
        await rig.services.coordinator.apply(preferences)
        await rig.services.keepRate()
        await rig.settle()
        #expect(try await rig.database.settings.value(for: ListeningSettings.playbackRate) == 1.0)
    }

    static func importBook(into services: HereBookServices) async throws -> BookRecord {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("hb-speed-\(UUID().uuidString).txt")
        try Data(TestContent.book.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        return try await services.importBook(from: file).book
    }

    static func settle(_ services: HereBookServices) async {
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
        let sameKey = try String(contentsOf: TestContent.configFile, encoding: .utf8)
            .replacingOccurrences(of: TestContent.configID, with: "same-key")
        try await rig.services.commitConfigImport(try rig.services.previewConfigImport(json: Data(sameKey.utf8)))
        let fingerprint = try #require(rig.secrets.secrets(for: SecretReference(configID: TestContent.configID))?.keyFingerprint)

        var meter = try #require(await ConfigImportTests.next(of: &meters) { $0.first?.configIDs.count == 2 }?.first)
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
        let counted = rig.cloud.requests.map(\.counted).reduce(0, +)
        meter = try #require(await ConfigImportTests.next(of: &meters) { $0.first?.totals.committed == counted }?.first)
        let hours = try #require(meter.hoursLeft)
        // About 0.2 s per character, two counted per character: tens of hours.
        #expect(hours > 5 && hours < 50)
        let ledger = try #require(await rig.services.scheduler.ledger(forKey: fingerprint))
        #expect(await ledger.totals() == meter.totals)

        // Hours of listening at the speed (design-2 §1.7): with nothing measured at 2×, the
        // voice's 1× pace ÷ 2, so half the hours for the same allowance.
        await rig.services.coordinator.pause()
        try await rig.services.update(ListeningSettings.playbackRate, to: 2)
        let committed = meter.totals
        meter = try #require(await ConfigImportTests.next(of: &meters) {
            $0.first?.totals == committed && $0.first?.hoursLeft != hours
        }?.first)
        let atDouble = try #require(meter.hoursLeft)
        #expect(abs(atDouble - hours / 2) < 0.01)
    }

    /// design-2 §3: a step keeps an amount per unit. Saved as the setting, the amounts of
    /// every unit reach the coordinator and come back from the settings and from a
    /// relaunch; switching the unit shows that unit's amount.
    @Test func perUnitStepAmountsTravelThroughTheSettings() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        var skip = SkipStep(.skip, unit: .second, amounts: [.second: 45, .sentence: 3])
        let steps = StepSettings(skip: skip, bigSkip: SkipStep(.bigSkip, unit: .minute))
        try await rig.services.update(ListeningSettings.steps, to: steps)
        await rig.settle()
        #expect(rig.services.coordinator.preferences.steps == steps)
        var stream = rig.services.settings().makeAsyncIterator()
        #expect(await stream.next()?.steps == steps)
        skip.unit = .sentence
        #expect(skip.amount == 3)
        skip.unit = .paragraph
        #expect(skip.amount == 1)
        #expect(steps.bigSkip.amount == 5)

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

    /// Play First (FINAL v4) reaches the scheduler and the coordinator; the download
    /// notifications reach the download runner; both are kept for the next launch.
    @Test func playFirstAndDownloadNotificationsAreSavedAndPushed() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        #expect(await rig.services.scheduler.settings.playFirst == .current)
        #expect(rig.services.coordinator.preferences.playFirst == .current)
        #expect(await rig.services.downloadRunner.notificationsEnabled)

        try await rig.services.update(ListeningSettings.playFirst, to: .downloads)
        try await rig.services.update(ListeningSettings.downloadNotifications, to: false)
        #expect(await rig.services.scheduler.settings.playFirst == .downloads)
        #expect(rig.services.coordinator.preferences.playFirst == .downloads)
        #expect(await rig.services.downloadRunner.notificationsEnabled == false)
        var values = rig.services.settings().makeAsyncIterator()
        let seen = await ConfigImportTests.next(of: &values) { $0.playFirst == .downloads && !$0.downloadNotifications }
        #expect(seen != nil)

        let next = rig.relaunched()
        defer { next.removeFiles() }
        try await next.launch()
        #expect(await next.services.scheduler.settings.playFirst == .downloads)
        #expect(next.services.coordinator.preferences.playFirst == .downloads)
        #expect(await next.services.downloadRunner.notificationsEnabled == false)
    }
}
