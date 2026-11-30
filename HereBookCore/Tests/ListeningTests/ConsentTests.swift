import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import Storage
import Testing
import TTSPlanning
@testable import Listening
@testable import ListeningScheduler

/// The consent before the first cloud request (PLAN 10 first run, 14: App Review 5.1.2(i)),
/// enforced in the facade: without it nothing reaches the cloud, whatever is stored.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ConsentTests {
    /// An enabled config with a key, a book playing: no text request and no reachability
    /// check go out, the scheduler holds no config, and the on-device voice reads. The config
    /// is listed and can be edited all the same.
    @Test func nothingReachesTheCloudBeforeConsent() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch(consenting: false)
        try await rig.importConfig()
        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(for: 20)

        #expect(rig.cloud.requests.isEmpty)
        #expect(rig.cloud.checks.isEmpty)
        #expect(await rig.services.scheduler.roster.all.isEmpty)
        #expect(rig.snapshot.state == .onDeviceVoice)
        #expect(!rig.voices.renders.isEmpty)
        var configs = rig.services.configs().makeAsyncIterator()
        #expect(await configs.next(isolation: #isolation)?.map(\.isEnabled) == [true])
        try await rig.services.setConfigEnabled(false, id: TestContent.configID)
        try await rig.services.setConfigEnabled(true, id: TestContent.configID)
        await rig.run(for: 5)
        #expect(rig.cloud.requests.isEmpty)
        #expect(rig.cloud.checks.isEmpty)
        var consent = rig.services.cloudConsent().makeAsyncIterator()
        #expect(await consent.next(isolation: #isolation) == .some(nil))
    }

    /// Once the user agrees, the stored config is handed over before the call returns and the
    /// cloud is used: a check, then text.
    @Test func consentLetsTheStoredConfigsBeUsed() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch(consenting: false)
        try await rig.importConfig()
        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        await rig.run(for: 2)
        #expect(rig.cloud.checks.isEmpty)

        let agreedAt = rig.dates.now()
        try await rig.services.giveCloudConsent()
        #expect(await rig.services.scheduler.roster.all.map(\.id) == [TestContent.configID])
        _ = try await rig.services.coordinator.play()
        #expect(await rig.run(until: { !rig.cloud.requests.isEmpty }, limit: 5))
        #expect(rig.cloud.checks.first.map { $0.at <= rig.cloud.requests[0].at } == true)
        var consent = rig.services.cloudConsent().makeAsyncIterator()
        #expect(await consent.next(isolation: #isolation) == agreedAt)
    }

    /// Withdrawing takes the configs away before it returns: no new request and no check
    /// follow (a buffer of one minute ahead would need more within the minute played after),
    /// while the response that was arriving is not canceled and its audio is kept.
    @Test func withdrawingStopsNewRequestsAtOnce() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        try await rig.services.update(ListeningSettings.buffer, to: BufferSettings(aheadMinutes: 1))
        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        #expect(await rig.run(until: { rig.snapshot.state == .playing }, limit: 5))
        rig.cloud.holdAnswers(true)
        let before = rig.cloud.requests.count
        #expect(await rig.run(until: { rig.cloud.requests.count > before }, limit: 60))

        try await rig.services.withdrawCloudConsent()
        let sent = rig.cloud.requests.count
        let checked = rig.cloud.checks.count
        let inFlight = rig.cloud.requests.filter { !$0.answered }.map(\.request.id)
        let stored = try rig.pieceRows(bookID: book.id).filter { $0.state == .complete }.count
        #expect(!inFlight.isEmpty)
        #expect(await rig.services.scheduler.roster.all.isEmpty)
        rig.cloud.holdAnswers(false)
        await rig.run(for: 60, step: 0.5)

        #expect(rig.cloud.requests.count == sent)
        #expect(rig.cloud.checks.count == checked)
        #expect(Set(rig.cloud.canceled).isDisjoint(with: inFlight))
        #expect(try rig.pieceRows(bookID: book.id).filter { $0.state == .complete }.count == stored + inFlight.count)
        var consent = rig.services.cloudConsent().makeAsyncIterator()
        #expect(await consent.next(isolation: #isolation) == .some(nil))
    }

    /// The consent is stored: the next launch hands the scheduler the configs and uses the
    /// cloud without being asked again; giving it again keeps the first date.
    @Test func consentSurvivesARelaunch() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        let agreed = try #require(try await rig.database.settings.value(for: PrivacySettings.cloudConsent))

        let next = rig.relaunched()
        try await next.launch(consenting: false)
        #expect(await next.services.scheduler.roster.all.map(\.id) == [TestContent.configID])
        try await next.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await next.services.coordinator.play()
        #expect(await next.run(until: { !next.cloud.requests.isEmpty }, limit: 5))
        try await next.services.giveCloudConsent()
        #expect(try await next.database.settings.value(for: PrivacySettings.cloudConsent) == agreed)
    }

    /// A withdrawal is stored too: the next launch starts without configs in the scheduler.
    @Test func aWithdrawalSurvivesARelaunch() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        try await rig.services.withdrawCloudConsent()

        let next = rig.relaunched()
        try await next.launch(consenting: false)
        #expect(await next.services.scheduler.roster.all.isEmpty)
        #expect(try await next.database.settings.value(for: PrivacySettings.cloudConsent) == nil)
    }

    /// design-2 §2.6 F2: opening a book warms the connection with the keyless check a Play
    /// would owe, only with the consent and a usable config; nothing else goes out.
    @Test func prepareToPlayWarmsOnlyWithConsentAndAConfig() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch(consenting: false)
        let book = try await rig.importBook()
        await rig.services.prepareToPlay(bookID: book.id)
        await rig.run(for: 1)
        try await rig.importConfig()
        await rig.services.prepareToPlay(bookID: book.id)
        await rig.run(for: 1)
        #expect(rig.cloud.checks.isEmpty, "no consent")

        try await rig.services.giveCloudConsent()
        await rig.run(for: 6)
        let before = rig.cloud.checks.count
        await rig.services.prepareToPlay(bookID: book.id)
        await rig.run(for: 1)
        #expect(rig.cloud.checks.count == before + 1, "one keyless check")
        #expect(rig.cloud.requests.isEmpty, "no text, no key")
    }
}
