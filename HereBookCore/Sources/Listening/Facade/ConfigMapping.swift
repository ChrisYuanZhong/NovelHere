import CoreModel
import Foundation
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
            keyFingerprint: stored.keyFingerprint, usageResetDay: stored.usageResetDay)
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
            unsupportedReason: shape.unsupportedReason, hasKey: stored.keyFingerprint != nil,
            link: link?.configs.first { $0.configID == stored.id })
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

/// What a stored config's JSON is, worked out once per use.
struct StoredConfigShape {
    let azure: AzureVoiceConfig?
    let unsupportedReason: UnsupportedReason?
    /// The host of the first request step, as the import screen showed it.
    let host: String?

    init(_ stored: StoredCloudConfig) {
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
    /// limits, reset day) kept.
    func replaced(by imported: StoredCloudConfig) -> StoredCloudConfig {
        var config = self
        config.name = imported.name
        config.storedJSON = imported.storedJSON
        config.keyFingerprint = imported.keyFingerprint
        return config
    }
}
