import CoreModel
import Foundation
import Synchronization
import ListeningContracts
import ListeningScheduler
import ListeningShared
import Storage
import TTSConfig
import TTSControl

// A stored cloud config as each reader takes it: the scheduler (`SchedulerConfig`), the
// settings list (`ConfigSummary`), the import confirmation (`ConfigImportCandidate`).

extension SchedulerConfig {
    /// The row, its JSON classified again (`TTSConfigImporter.classify`: a later version
    /// may understand a shape this one saved as unsupported).
    init(_ stored: StoredCloudConfig) {
        self.init(
            id: stored.id, azure: StoredConfigShape(stored).azure, isEnabled: stored.isEnabled, tier: stored.tier,
            hasSucceededBefore: stored.hasSucceededBefore, requestSize: stored.requestSize,
            requestsPerMinute: stored.requestsPerMinute ?? ProviderLimitDefaults.requestsPerMinute,
            keyFingerprint: stored.keyFingerprint, usageResetDay: stored.usageResetDay,
            firstRequestSize: stored.firstRequestSize)
    }
}

extension ConfigSummary {
    init(_ stored: StoredCloudConfig, link: LinkStatus?) {
        let shape = StoredConfigShape(stored)
        // The scheduler's rule for the size, with and without the user's value.
        func requestSize(_ value: Int?) -> Int {
            SchedulerConfig(id: stored.id, azure: shape.azure, requestSize: value, keyFingerprint: nil).requestSize
        }
        self.init(
            id: stored.id, name: stored.name, host: shape.host, voice: shape.azure?.voice, isEnabled: stored.isEnabled,
            tier: stored.tier, requestSize: requestSize(stored.requestSize), defaultRequestSize: requestSize(nil),
            requestSizeSource: stored.requestSizeSource(shape),
            firstRequestSize: FirstRequestSize.clamped(stored.firstRequestSize ?? FirstRequestSize.defaultCharacters),
            unsupportedReason: shape.unsupportedReason, hasKey: stored.keyFingerprint != nil,
            keyID: ConfigSummary.keyID(ofFingerprint: stored.keyFingerprint), azure: shape.azure,
            speed: stored.speed ?? PlaybackRate.normal, link: link?.configs.first { $0.configID == stored.id })
    }
}

extension StoredCloudConfig {
    /// Where the later request size comes from: the user's value, else a `maxWordCount` the
    /// importer reads as a size (a number of at least 1, as `TTSConfigImporter` takes it),
    /// else the default.
    func requestSizeSource(_ shape: StoredConfigShape) -> RequestSizeSource {
        if requestSize != nil { return .user }
        if shape.azure != nil, let size = storedJSON["maxWordCount"]?.looseDouble, size >= 1 { return .importedFile }
        return .default
    }
}

extension AzureVoiceConfig {
    /// The config as the scheduler's roster makes it at the listening speed `rate`
    /// (design-2 §1.3): the prosody rate of `PlaybackRate.ssmlRate`, for a voice that
    /// `supportsProsody`; none for a Fixed Speed voice or at 1×. A rate of an imported
    /// template is replaced.
    func atSpeed(_ rate: Double) -> AzureVoiceConfig {
        var config = self
        config.serverRate = supportsProsody ? PlaybackRate.ssmlRate(rate) : nil
        return config
    }
}

extension ConfigImportCandidate {
    init(_ imported: ImportedCloudConfig, existingIDs: Set<String>) {
        self.init(
            id: imported.id, name: imported.name, group: imported.group, destinationHost: imported.destinationHost,
            voice: imported.azure?.voice, unsupportedReason: imported.unsupportedReason,
            replacesExisting: existingIDs.contains(imported.id), hasKey: imported.secrets.keyFingerprint != nil)
    }
}

/// What a stored config's JSON is (`TTSConfigImporter.classify`). Worked out once per
/// config and JSON in the process: the lists, meters, records and the Download sheet read
/// every config's shape at every change, and a config's JSON changes only when it is saved.
struct StoredConfigShape: Sendable {
    let azure: AzureVoiceConfig?
    let unsupportedReason: UnsupportedReason?
    /// The host of the first request step, as the import screen showed it.
    let host: String?

    /// The shapes worked out so far, by config id, with the JSON each was worked out from.
    private static let known = Mutex<[String: (json: JSONValue, shape: StoredConfigShape)]>([:])

    init(_ stored: StoredCloudConfig) {
        if let known = Self.known.withLock({ $0[stored.id] }), known.json == stored.storedJSON {
            self = known.shape
            return
        }
        self.init(classifying: stored)
        let shape = self
        Self.known.withLock { $0[stored.id] = (stored.storedJSON, shape) }
    }

    private init(classifying stored: StoredCloudConfig) {
        switch TTSConfigImporter.classify(stored.storedJSON) {
        case .azure(let config):
            azure = config
            unsupportedReason = nil
        case .unsupported(let reason):
            azure = nil
            unsupportedReason = reason
        }
        let url = stored.storedJSON["ttsHandles"]?.arrayValue?.first?["url"]?.stringValue
        host = azure?.host ?? url.flatMap { URLComponents(string: $0)?.host?.lowercased() }
    }
}

extension StoredCloudConfig {
    /// A config imported again under the id of this one (an edited export): the new name,
    /// JSON and key fingerprint, and what the user set on this one (enabled, tier, sizes,
    /// limits, reset day, speed) kept.
    func replaced(by imported: StoredCloudConfig) -> StoredCloudConfig {
        var config = self
        config.name = imported.name
        config.storedJSON = imported.storedJSON
        config.keyFingerprint = imported.keyFingerprint
        return config
    }
}
