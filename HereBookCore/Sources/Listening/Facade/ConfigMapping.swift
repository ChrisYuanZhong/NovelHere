import CoreModel
import Foundation
import Synchronization
import ListeningContracts
import ListeningScheduler
import ListeningShared
import Storage
import TTSConfig
import TTSControl

// A stored cloud config as each reader takes it: the scheduler (`SchedulerConfig`) and the
// settings list (`ConfigSummary`).

extension SchedulerConfig {
    /// The row, its JSON read again (`StoredConfigReader.classify`: a later version may
    /// understand a shape an earlier one saved as unsupported).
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
    /// reader reads as a size (a number of at least 1, as `StoredConfigReader` takes it),
    /// else the default. Add Voice sets the user's value, so in practice `.importedFile` is
    /// a voice an earlier build imported (the owner's says 700).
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

/// What a stored config's JSON is (`StoredConfigReader.classify`). Worked out once per
/// config and JSON in the process: the lists, meters, records and the Download sheet read
/// every config's shape at every change, and a config's JSON changes only when it is saved.
struct StoredConfigShape: Sendable {
    let azure: AzureVoiceConfig?
    let unsupportedReason: UnsupportedReason?
    /// The host of the first request step, also of a config v1 cannot use.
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
        switch StoredConfigReader.classify(stored.storedJSON) {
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
