import CoreModel
import Foundation
import ListeningContracts
import TTSControl

/// The rate limiter and the usage ledger of one subscription key (PLAN 6.5, 6.6): every
/// config with the same `SchedulerConfig.keyFingerprint` takes its slots and its
/// reservations from them.
///
/// Made by `SynthesisScheduler.setConfigs` the first time a key is seen, and kept for the
/// life of the process, also while no config has the key: a second ledger over the same
/// stored record would read the first one's reservations as left by a killed process,
/// and a second limiter would start with an empty log. A request in flight keeps the
/// resources it was sent with.
final class KeyResources: Sendable {
    let limiter: KeyLimiter
    let ledger: UsageLedger

    /// A failed write or read of the key's usage record goes to the diagnostics log.
    init(
        fingerprint: String, terms: KeyTerms, usageStore: any UsageStore, clock: any TimeSource, dates: any DateSource,
        diagnostics: any DiagnosticsSink
    ) {
        limiter = KeyLimiter(
            requestsPerMinute: terms.requestsPerMinute, maxInFlightTotal: terms.maxRequestsAtOnce, clock: clock)
        ledger = UsageLedger(
            keyFingerprint: fingerprint, resetDay: terms.resetDay ?? 1, store: usageStore, clock: clock,
            currentDate: { dates.now() },
            storeFailed: { failure in
                diagnostics.record(.storage(StorageDiagnostic(failure == .save ? .writeFailed : .readFailed)))
            })
    }

    /// The key's configs changed: a new limit goes to the limiter (which keeps the starts
    /// of the last minute), a new reset day to the ledger.
    func apply(_ terms: KeyTerms) async {
        limiter.setLimits(requestsPerMinute: terms.requestsPerMinute, maxInFlightTotal: terms.maxRequestsAtOnce)
        if let day = terms.resetDay, day != (await ledger.resetDay) {
            await ledger.setResetDay(day)
        }
    }
}

/// What the configs of one key say about it together; for a key no config has yet (the
/// setup's unsaved key), what the call asking for a slot says (`oneOffSlot`).
public struct KeyTerms: Sendable, Equatable {
    /// The smallest "requests per minute" among the key's configs: the limiter keeps 2 of
    /// them free (PLAN 5.3, 6.5).
    public var requestsPerMinute: Int
    /// The reset day of the first config in the user's order that sets one.
    public var resetDay: Int?
    /// The smallest "Requests at Once" among the key's configs (decision 96, an OpenAI-
    /// compatible server's); nil when none sets one (Azure).
    public var maxRequestsAtOnce: Int?

    public init(
        requestsPerMinute: Int = ProviderLimitDefaults.requestsPerMinute, resetDay: Int? = nil,
        maxRequestsAtOnce: Int? = nil
    ) {
        self.requestsPerMinute = max(1, requestsPerMinute)
        self.resetDay = resetDay
        self.maxRequestsAtOnce = maxRequestsAtOnce.map { max(1, $0) }
    }

    /// Per key fingerprint, from the configs in the user's order. Configs without a key
    /// have no terms.
    static func byFingerprint(_ configs: [SchedulerConfig]) -> [String: KeyTerms] {
        var terms: [String: KeyTerms] = [:]
        for config in configs {
            guard let fingerprint = config.keyFingerprint else { continue }
            var entry = terms[fingerprint] ?? KeyTerms(requestsPerMinute: config.requestsPerMinute, resetDay: nil)
            entry.requestsPerMinute = min(entry.requestsPerMinute, config.requestsPerMinute)
            if entry.resetDay == nil { entry.resetDay = config.usageResetDay }
            if let cap = config.voice?.maxRequestsAtOnce {
                entry.maxRequestsAtOnce = min(entry.maxRequestsAtOnce ?? cap, cap)
            }
            terms[fingerprint] = entry
        }
        return terms
    }
}
