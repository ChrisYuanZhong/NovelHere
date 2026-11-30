import CoreModel
import Foundation
import Testing
@testable import TTSControl

/// design-3 §6.4: the 429 evidence of a config survives Resume and relaunch, so four 429
/// probes over several background runs still add up to `quotaSuspected`.
@Suite struct ConfigHealthMemoryTests {
    /// A first 429 at `start`, then `probes` probes answered with 429 when each is due.
    private func afterProbes(
        _ probes: Int, tier: ConfigTier = .f0, start: TimeInterval = 0
    ) -> (health: ProviderHealth, now: TimeInterval) {
        var health = ProviderHealth.withoutJitter(tier: tier)
        var generator = SplitMix64(seed: 1)
        var now = start
        health.recordRateLimited(retryAfter: nil, requestStartedAt: now, now: now, using: &generator)
        for _ in 0..<probes {
            guard let due = health.probeTime(now: now, bufferedSeconds: .infinity) else { break }
            now = due
            health.recordRateLimited(retryAfter: nil, requestStartedAt: now, now: now, using: &generator)
        }
        return (health, now)
    }

    /// Through JSON, as the app stores it.
    private func reloaded(_ memory: ConfigHealthMemory) throws -> ConfigHealthMemory {
        try JSONDecoder().decode(ConfigHealthMemory.self, from: JSONEncoder().encode(memory))
    }

    @Test func aRunOf429sRoundTripsAndAgesByTheWallClock() throws {
        // 429 at 0, probes at 30 and 90: three in a row.
        let before = afterProbes(2)
        #expect(before.now == 90)
        #expect(before.health.state == .rateLimited(until: 210, consecutive: 3))
        let memory = try #require(before.health.memory(configID: "a", now: 100))
        #expect(memory == ConfigHealthMemory(
            configID: "a", consecutive429: 3, first429SecondsAgo: 100, last429SecondsAgo: 10))
        #expect(try reloaded(memory) == memory)

        // 200 s of wall-clock time pass; the new process's clock starts at 5.
        let aged = try #require(memory.aged(by: 200))
        #expect(aged.first429SecondsAgo == 300 && aged.last429SecondsAgo == 210)
        var after = ProviderHealth.withoutJitter(tier: .f0)
        after.restore(aged, now: 5)
        // The wait is the ladder's third step (120 s) from the last 429, which was 210 s ago.
        #expect(after.state == .rateLimited(until: -85, consecutive: 3))
        // So the probe is due at once (a time before now means now).
        #expect(try #require(after.probeTime(now: 5, bufferedSeconds: .infinity)) <= 5)
        #expect(after.memory(configID: "a", now: 5) == aged)
    }

    @Test func theQuotaStatesRoundTrip() throws {
        let suspected = afterProbes(5)
        #expect(suspected.health.state == .quotaSuspected)
        let memory = try #require(suspected.health.memory(configID: "a", now: suspected.now))
        #expect(memory.quotaState == .suspected && memory.consecutive429 == 0)
        #expect(memory.quotaEnteredSecondsAgo == 0 && memory.first429SecondsAgo == 690)
        var restored = ProviderHealth.withoutJitter(tier: .f0)
        restored.restore(try reloaded(memory).aged(by: 60)!, now: 1_000)
        #expect(restored.state == .quotaSuspected)
        // The probe schedule runs on from the last rejection: every 5 minutes in the first hour.
        #expect(restored.probeTime(now: 1_000, bufferedSeconds: .infinity) == 1_240)

        let exhausted = ProviderHealth.withoutJitter(tier: .f0).quotaExhausted(at: 50)
        let exhaustedMemory = try #require(exhausted.memory(configID: "b", now: 80))
        #expect(exhaustedMemory.quotaState == .exhausted && exhaustedMemory.quotaEnteredSecondsAgo == 30)
        var back = ProviderHealth.withoutJitter(tier: .s0)
        back.restore(exhaustedMemory, now: 10)
        // The server said so: on every tier.
        #expect(back.state == .quotaExhausted)
        #expect(back.failureBelongsToConfig(now: 10, bufferedSeconds: 3_600))
    }

    /// The test design-3 §11 names: three 429 probes, a relaunch, then a fourth 10+ minutes
    /// after the first.
    @Test func fourProbesAcrossARelaunchGiveQuotaSuspected() throws {
        // The first 429 at 0, probes at 30, 90 and 210.
        let before = afterProbes(3)
        #expect(before.now == 210)
        #expect(before.health.state == .rateLimited(until: 450, consecutive: 4))
        let saved = try #require(before.health.memory(configID: "a", now: before.now))

        // The app ends; 400 s later it is launched again, its clock now reading 1,000.
        let aged = try #require(try reloaded(saved).aged(by: 400))
        var relaunched = ProviderHealth.withoutJitter(tier: .f0)
        relaunched.restore(aged, now: 1_000)
        // The probe was due 240 s after the last 429, before the relaunch: due at once.
        #expect(relaunched.probeTime(now: 1_000, bufferedSeconds: .infinity) == 840)
        var generator = SplitMix64(seed: 1)
        relaunched.recordRateLimited(retryAfter: nil, requestStartedAt: 1_000, now: 1_000, using: &generator)
        // 610 s after the first 429, the fourth probe: the quota is suspected.
        #expect(relaunched.state == .quotaSuspected)

        // Without the memory the same 429 would be the first of a new run.
        var forgetful = ProviderHealth.withoutJitter(tier: .f0)
        forgetful.recordRateLimited(retryAfter: nil, requestStartedAt: 1_000, now: 1_000, using: &generator)
        #expect(forgetful.state == .rateLimited(until: 1_030, consecutive: 1))
    }

    @Test func a200ClearsIt() {
        let health = afterProbes(2).health.succeeded(at: 200)
        #expect(health.memory(configID: "a", now: 200) == nil)
        let quota = afterProbes(5).health.succeeded(at: 2_000)
        #expect(quota.memory(configID: "a", now: 2_000) == nil)
    }

    @Test func twentyFourHoursClearIt() throws {
        let memory = try #require(afterProbes(2).health.memory(configID: "a", now: 90))
        #expect(memory.newestSecondsAgo == 0)
        #expect(memory.aged(by: ConfigHealthMemory.lifetimeSeconds) != nil)
        #expect(memory.aged(by: ConfigHealthMemory.lifetimeSeconds + 1) == nil)
        // A wall clock set back counts as no time passed.
        #expect(memory.aged(by: -3_600) == memory)
        // The newest evidence counts: a quota state entered long ago whose latest probe was
        // rejected an hour ago is kept.
        let probedLately = ConfigHealthMemory(
            configID: "a", consecutive429: 0, first429SecondsAgo: 30 * 3_600, last429SecondsAgo: 3_600,
            quotaState: .suspected, quotaEnteredSecondsAgo: 29 * 3_600)
        #expect(probedLately.aged(by: 60) != nil)
    }

    @Test func aNewUsageMonthClearsIt() {
        let takenAt = utcDate(2026, 11, 30, 23, 50)
        let memory = ConfigHealthMemory(
            configID: "a", consecutive429: 0, first429SecondsAgo: 2 * 3_600, last429SecondsAgo: 60,
            quotaState: .suspected, quotaEnteredSecondsAgo: 3_600)
        // It began at 21:50 on the 30th: a month starting on the 1st ends what it says.
        #expect(memory.began(before: utcDate(2026, 12, 1), takenAt: takenAt))
        #expect(!memory.began(before: utcDate(2026, 11, 30, 21), takenAt: takenAt))
        #expect(!ConfigHealthMemory(configID: "a", consecutive429: 0).began(before: .distantFuture, takenAt: takenAt))
    }

    @Test func anS0TierNeverRestoresQuotaSuspected() throws {
        let memory = try #require(afterProbes(5).health.memory(configID: "a", now: 690))
        #expect(memory.quotaState == .suspected)
        var paid = ProviderHealth.withoutJitter(tier: .s0)
        paid.restore(memory, now: 690)
        // As `setTier(.s0)` does: the last step of the capacity ladder from the last 429.
        #expect(paid.state == .rateLimited(until: 930, consecutive: 5))
        for tier in [ConfigTier.f0, .unknown] {
            var free = ProviderHealth.withoutJitter(tier: tier)
            free.restore(memory, now: 690)
            #expect(free.state == .quotaSuspected)
        }
    }

    /// What a config learned since launch is newer than any memory.
    @Test func aConfigThatLearnedSomethingKeepsIt() throws {
        let memory = try #require(afterProbes(5).health.memory(configID: "a", now: 690))
        var limited = ProviderHealth.withoutJitter(tier: .f0).rateLimited(at: 10)
        let before = limited
        limited.restore(memory, now: 20)
        #expect(limited == before)
        var rejected = ProviderHealth.withoutJitter(tier: .f0).unauthorized(at: 10)
        rejected.restore(memory, now: 20)
        #expect(rejected.state == .authFailed)
        // Key and config errors wait for the user: not remembered.
        #expect(rejected.memory(configID: "a", now: 20) == nil)
        #expect(ProviderHealth().misconfigured(at: 1).memory(configID: "a", now: 2) == nil)
    }

    @Test func storageKeepsTheTimesAsDates() {
        let takenAt = utcDate(2026, 11, 30, 12)
        let memory = ConfigHealthMemory(
            configID: "a", consecutive429: 4, first429SecondsAgo: 600, last429SecondsAgo: 30)
        let dates = memory.dates(takenAt: takenAt)
        #expect(dates.first429At == utcDate(2026, 11, 30, 11, 50))
        #expect(dates.last429At == utcDate(2026, 11, 30, 11, 59, 30))
        #expect(dates.quotaEnteredAt == nil)
        let read = ConfigHealthMemory(
            configID: "a", consecutive429: 4, first429At: dates.first429At, last429At: dates.last429At,
            quotaState: .none, quotaEnteredAt: nil, takenAt: takenAt)
        #expect(read == memory)
        #expect(ConfigHealthMemory.QuotaState.allCases.map(\.rawValue) == ["none", "suspected", "exhausted"])
    }

    @Test func theGateSavesAndRestoresEveryConfig() throws {
        let harness = GateHarness(configs: ["a", "b"])
        harness.warmUp("a")
        harness.send("a", TextResult(outcome: .httpStatus(429)))
        #expect(harness.state("a") == .rateLimited(until: harness.now + 30, consecutive: 1))
        let saved = harness.gate.configHealthMemory(now: harness.now + 15)
        #expect(saved == [ConfigHealthMemory(configID: "a", consecutive429: 1, first429SecondsAgo: 15, last429SecondsAgo: 15)])

        // Relaunch: "a" registers before the restore, "c" after it, "b" has nothing.
        var gate = CloudGate<String>()
        var health = ProviderHealth.Configuration()
        health.cooldownJitterFraction = 0
        gate.register("a", host: GateHarness.host, tier: .f0, healthConfiguration: health)
        let pendingC = ConfigHealthMemory(configID: "c", consecutive429: 2, first429SecondsAgo: 100, last429SecondsAgo: 40)
        gate.restoreConfigHealth(saved + [pendingC], now: 500)
        #expect(gate.health(for: "a")?.state == .rateLimited(until: 515, consecutive: 1))
        // Not registered yet: kept, and saved again aged to the time of the save.
        #expect(gate.configHealthMemory(now: 510).last == ConfigHealthMemory(
            configID: "c", consecutive429: 2, first429SecondsAgo: 110, last429SecondsAgo: 50))
        gate.register("c", host: GateHarness.host, tier: .f0, healthConfiguration: health)
        #expect(gate.health(for: "c")?.state == .rateLimited(until: 520, consecutive: 2))
        gate.register("b", host: GateHarness.host, healthConfiguration: health)
        #expect(gate.health(for: "b")?.state == .healthy)
        #expect(gate.configHealthMemory(now: 500).map(\.configID) == ["a", "c"])

        // A memory for a config that is removed before it registers is forgotten.
        gate.restoreConfigHealth([ConfigHealthMemory(configID: "d", consecutive429: 1, last429SecondsAgo: 1)], now: 500)
        gate.remove("d")
        #expect(!gate.configHealthMemory(now: 500).map(\.configID).contains("d"))
    }
}
