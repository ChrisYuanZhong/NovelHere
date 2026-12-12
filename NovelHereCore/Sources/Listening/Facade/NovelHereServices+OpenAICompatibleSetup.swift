import AzureTTS
import CoreModel
import Foundation
import ListeningContracts
import ListeningScheduler
import Storage
import TTSConfig
import TTSControl

// The OpenAI-compatible server's setup and editor (decision 96): the server check, the
// lists, Add Voice and the editor's save. Every network call goes through the one path of
// `NovelHereServices+AzureSetup` (`oneOffCloudCall`): consent, the DEBUG stub, a slot of the
// key's (or the keyless server's) limiter, the usage reservation, the answer.

/// What a server said about itself (decision 96): its base URL as normalized, its models
/// (`GET /models`), and its voices (`GET /audio/voices`, which not every server has).
public struct OpenAICompatibleServerInfo: Sendable, Equatable {
    /// `OpenAICompatibleVoiceConfig.normalizedBaseURL` of the address.
    public var baseURL: String
    /// The server's models in its order; nil when it has no model list (404, 405).
    public var models: [String]?
    /// The server's voices; nil when it has no voice list.
    public var voices: [OpenAICompatibleVoiceConfig.VoiceChoice]?

    public init(baseURL: String, models: [String]?, voices: [OpenAICompatibleVoiceConfig.VoiceChoice]?) {
        self.baseURL = baseURL
        self.models = models
        self.voices = voices
    }
}

/// A voice's monthly allowance as the Advanced page sets it: none (a server with no monthly
/// quota, the row's tier S0) or a number of characters.
public enum MonthlyAllowance: Sendable, Equatable, Hashable {
    case none
    case characters(Int)

    /// The row's columns: the allowance, and the tier that tells the gate whether a quota
    /// exists (PLAN 6.7: `quotaSuspected` only where one may).
    var columns: (allowance: Int?, tier: ConfigTier) {
        switch self {
        case .none: (nil, .s0)
        case .characters(let count): (max(1, count), .unknown)
        }
    }

    public var characters: Int? {
        if case .characters(let count) = self { count } else { nil }
    }
}

/// Page 3's Add of an OpenAI-compatible voice. Prints redacted.
public struct OpenAICompatibleVoiceSetup: Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    public var name: String
    /// The key as typed (trimmed on use); empty for a server that takes none. It reaches
    /// only the Keychain.
    public var key: String
    /// The server, model, voice and options of page 2. `usesKey` follows the key; its
    /// `maxRequestCharacters` is replaced by `laterRequestSize`, and a speed in it is
    /// dropped.
    public var config: OpenAICompatibleVoiceConfig
    public var firstRequestSize: Int
    public var laterRequestSize: Int
    public var requestsPerMinute: Int
    public var monthlyAllowance: MonthlyAllowance

    public init(
        name: String, key: String, config: OpenAICompatibleVoiceConfig,
        firstRequestSize: Int = FirstRequestSize.defaultCharacters,
        laterRequestSize: Int = OpenAICompatibleVoiceConfig.defaultRequestCharacters,
        requestsPerMinute: Int = ProviderLimitDefaults.requestsPerMinute,
        monthlyAllowance: MonthlyAllowance = .characters(ProviderLimitDefaults.monthlyAllowance)
    ) {
        self.name = name
        self.key = key
        self.config = config
        self.firstRequestSize = firstRequestSize
        self.laterRequestSize = laterRequestSize
        self.requestsPerMinute = requestsPerMinute
        self.monthlyAllowance = monthlyAllowance
    }

    public var description: String {
        "OpenAICompatibleVoiceSetup(name: \(name), voice: \(config.voice), key: <redacted>)"
    }

    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["setup": description], displayStyle: .struct) }
}

/// The OpenAI-compatible voice editor's confirmed draft (decision 46's way): the settings as
/// they should be (the server and whether it takes a key are kept as saved), and the
/// columns that changed (nil keeps a column as stored).
public struct OpenAICompatibleVoiceChanges: Sendable, Equatable {
    public var name: String?
    /// Model, voice, voice list, speed support, extra fields and the wait for an answer.
    public var config: OpenAICompatibleVoiceConfig?
    public var requestSize: Int?
    public var firstRequestSize: Int?
    public var requestsPerMinute: Int?
    public var monthlyAllowance: MonthlyAllowance?
    public var isEnabled: Bool?
    public var speed: Double?
    /// The day the usage month starts (1...28, UTC; owner question 24), for every voice on
    /// the key (or the keyless server).
    public var usageResetDay: Int?

    public init(
        name: String? = nil, config: OpenAICompatibleVoiceConfig? = nil, requestSize: Int? = nil,
        firstRequestSize: Int? = nil, requestsPerMinute: Int? = nil, monthlyAllowance: MonthlyAllowance? = nil,
        isEnabled: Bool? = nil, speed: Double? = nil, usageResetDay: Int? = nil
    ) {
        self.name = name
        self.config = config
        self.requestSize = requestSize
        self.firstRequestSize = firstRequestSize
        self.requestsPerMinute = requestsPerMinute
        self.monthlyAllowance = monthlyAllowance
        self.isEnabled = isEnabled
        self.speed = speed
        self.usageResetDay = usageResetDay
    }

    public var isEmpty: Bool {
        name == nil && config == nil && requestSize == nil && firstRequestSize == nil && requestsPerMinute == nil
            && monthlyAllowance == nil && isEnabled == nil && speed == nil && usageResetDay == nil
    }
}

/// The range of the requests-per-minute setting: at least 3 (the limiter keeps 2 unused),
/// at most 60 (it spaces starts a second apart, so no more can start in a minute).
public enum RequestsPerMinuteSetting {
    public static let range = 3...60
}

extension NovelHereServices {
    // MARK: - The server (decision 96)

    /// Page 1's Next: the address normalized, then the server's model list with the typed
    /// key (none when it's empty), then its voice list when it has one. A server without a
    /// model list (404, 405) is reachable all the same: the model is typed. Bills nothing.
    public func checkOpenAICompatibleServer(
        address: String, key: String
    ) async throws(CloudCallFailure) -> OpenAICompatibleServerInfo {
        try requireCloudConsent()
        guard let baseURL = OpenAICompatibleVoiceConfig.normalizedBaseURL(address) else { throw .invalidAddress }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, !CloudCallKey.canBeAHeader(trimmed) { throw .invalidKey }
        return try await serverLists(baseURL: baseURL, usesKey: !trimmed.isEmpty, key: .unsaved(trimmed))
    }

    /// The editor's Refresh: the saved voice's server lists, with its stored key.
    public func refreshOpenAICompatibleLists(configID: String) async throws(CloudCallFailure) -> OpenAICompatibleServerInfo {
        try requireCloudConsent()
        guard let stored = storedConfigs.first(where: { $0.id == configID }),
              let server = StoredConfigShape(stored).openAICompatible else { throw .missingKey }
        return try await serverLists(baseURL: server.baseURL, usesKey: server.usesKey, key: .config(id: configID))
    }

    private func serverLists(
        baseURL: String, usesKey: Bool, key: CloudCallKey
    ) async throws(CloudCallFailure) -> OpenAICompatibleServerInfo {
        let probe = OpenAICompatibleVoiceConfig(baseURL: baseURL, model: "", voice: "", usesKey: usesKey)
        guard let modelsURL = probe.modelsURL, let voicesURL = probe.voicesURL else { throw .invalidAddress }
        let answer = try await oneOffCloudCall(
            .openAICompatibleList(url: modelsURL, baseURL: baseURL, usesKey: usesKey), key: key, regionID: "").response
        var models: [String]?
        switch answer.status {
        case 404, 405:
            models = nil
        default:
            if let failure = CloudCallFailure.fromOpenAICompatible(
                answer, keyIsUnsaved: key.isUnsaved, sentKey: usesKey) {
                throw failure
            }
            guard let listed = OpenAICompatibleLists.models(answer.body) else { throw .notOpenAICompatible }
            models = listed
        }
        // Not every server lists its voices: anything but a list is "none".
        let voicesAnswer = try? await oneOffCloudCall(
            .openAICompatibleList(url: voicesURL, baseURL: baseURL, usesKey: usesKey), key: key, regionID: ""
        ).response
        let voices = voicesAnswer.flatMap { $0.isSuccess ? OpenAICompatibleLists.voices($0.body) : nil }
        return OpenAICompatibleServerInfo(baseURL: baseURL, models: models, voices: voices?.isEmpty == true ? nil : voices)
    }

    // MARK: - Add Voice and the editor

    /// Page 3's Add: the key (when there is one) to the Keychain under a new id, then the
    /// row (`makeStoredJSON`, no key in it, with the sizes and limits), then the configs
    /// pushed. A server that takes no key gets no Keychain item; its row names the server's
    /// identity instead (`keylessFingerprint`). Returns the new id.
    public func addOpenAICompatibleVoice(_ setup: OpenAICompatibleVoiceSetup) async throws(ConfigSaveFailure) -> String {
        #if DEBUG
            let isEnabled = oneOffStub == nil
        #else
            let isEnabled = true
        #endif
        return try await addOpenAICompatibleVoice(setup, id: UUID().uuidString, isEnabled: isEnabled)
    }

    func addOpenAICompatibleVoice(
        _ setup: OpenAICompatibleVoiceSetup, id: String, isEnabled: Bool = true
    ) async throws(ConfigSaveFailure) -> String {
        let name = setup.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw .emptyName }
        let key = setup.key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty, !CloudCallKey.canBeAHeader(key) { throw .invalidKey }
        var config = setup.config
        config.usesKey = !key.isEmpty
        config.serverRate = nil
        config.maxRequestCharacters = RequestSize.clamped(
            setup.laterRequestSize, to: OpenAICompatibleVoiceConfig.requestSizeRange)
        guard OpenAICompatibleVoiceConfig.normalizedBaseURL(config.baseURL) != nil, !config.model.isEmpty,
              !config.voice.isEmpty else { throw .voiceNotListed }
        let secrets = ConfigSecrets(primary: key.isEmpty ? nil : key)
        let fingerprint = secrets.keyFingerprint ?? OpenAICompatibleVoiceConfig.keylessFingerprint(baseURL: config.baseURL)
        let allowance = setup.monthlyAllowance.columns
        let row = StoredCloudConfig(
            id: id, name: name, storedJSON: config.makeStoredJSON(name: name, id: id), isEnabled: isEnabled,
            tier: allowance.tier, requestSize: config.maxRequestCharacters,
            requestsPerMinute: Self.clampedRequestsPerMinute(setup.requestsPerMinute),
            monthlyAllowance: allowance.allowance, keyFingerprint: fingerprint,
            firstRequestSize: FirstRequestSize.clamped(setup.firstRequestSize))
        let reference = SecretReference(configID: id)
        if !key.isEmpty {
            do throws(SecretStoreError) {
                try environment.secrets.store(secrets, for: reference)
            } catch {
                throw .secretStoreFailed
            }
        }
        do throws(StorageError) {
            try await database.cloudConfigs.insert(row, knownSecrets: secrets)
        } catch {
            if !key.isEmpty { try? environment.secrets.remove(reference) }
            throw .storage(error)
        }
        await pushConfigs()
        return id
    }

    /// The editor's checkmark: every change in one write, as `saveAzureVoice` does
    /// (decision 46): the row's JSON written again (the server and `usesKey` as saved), the
    /// columns that changed, one push, and one retune when the voice's audio changes.
    @discardableResult
    public func saveOpenAICompatibleVoice(
        id: String, _ changes: OpenAICompatibleVoiceChanges
    ) async throws(ConfigSaveFailure) -> AzureVoiceEditResult {
        let stored: StoredCloudConfig
        do throws(StorageError) {
            guard let row = try await database.cloudConfigs.config(id: id) else { throw .notFound }
            stored = row
        } catch .notFound {
            throw .notFound
        } catch {
            throw .storage(error)
        }
        guard let saved = StoredConfigShape(stored).openAICompatible else { throw .notAzure }
        var row = stored
        if let name = changes.name {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw .emptyName }
            row.name = trimmed
        }
        var config = saved
        if let edited = changes.config {
            config = edited
            config.baseURL = saved.baseURL
            config.usesKey = saved.usesKey
            config.serverRate = nil
            guard !config.model.isEmpty, !config.voice.isEmpty else { throw .voiceNotListed }
        }
        if let size = changes.requestSize {
            row.requestSize = RequestSize.clamped(size, to: OpenAICompatibleVoiceConfig.requestSizeRange)
            config.maxRequestCharacters = row.requestSize ?? config.maxRequestCharacters
        }
        row.storedJSON = config.makeStoredJSON(name: row.name, id: id)
        if let size = changes.firstRequestSize { row.firstRequestSize = FirstRequestSize.clamped(size) }
        if let perMinute = changes.requestsPerMinute { row.requestsPerMinute = Self.clampedRequestsPerMinute(perMinute) }
        if let allowance = changes.monthlyAllowance {
            row.monthlyAllowance = allowance.columns.allowance
            row.tier = allowance.columns.tier
        }
        if let isEnabled = changes.isEnabled { row.isEnabled = isEnabled }
        if let speed = changes.speed { row.speed = PlaybackRate.normalized(speed, in: OpenAICompatibleVoiceConfig.speedRange) }
        if let day = changes.usageResetDay { row.usageResetDay = Self.clampedResetDay(day) }
        let before = saved.atSpeed(stored.speed ?? PlaybackRate.normal).fingerprint
        let after = config.atSpeed(row.speed ?? PlaybackRate.normal).fingerprint
        let affectsAudio = before != after
        let secrets: ConfigSecrets?
        if saved.usesKey {
            do throws(SecretStoreError) {
                secrets = try environment.secrets.secrets(for: SecretReference(configID: id))
            } catch {
                throw .secretUnreadable
            }
        } else {
            secrets = nil
        }
        if affectsAudio { configRevision += 1 }
        do throws(StorageError) {
            // A new usage day is the key's: written on its other configs in the same
            // transaction (owner question 24).
            try await database.cloudConfigs.update(
                row, knownSecrets: secrets ?? ConfigSecrets(), setsKeyUsageResetDay: changes.usageResetDay != nil)
        } catch {
            await pushConfigs()
            if affectsAudio { await retuneAfterOpenAICompatibleEdit(configID: id, previousFingerprint: before) }
            throw .storage(error)
        }
        await pushConfigs()
        if affectsAudio { await retuneAfterOpenAICompatibleEdit(configID: id, previousFingerprint: before) }
        let others = storedConfigs.filter { $0.id != id }.compactMap { StoredConfigShape($0).voice?.fingerprint }
        let leaving = affectsAudio && !before.isSameVoice(as: after) && !others.contains { $0.isSameVoice(as: before) }
        return AzureVoiceEditResult(affectsAudio: affectsAudio, earlierVoice: leaving ? before.ignoringRate : nil)
    }

    private func retuneAfterOpenAICompatibleEdit(configID: String, previousFingerprint: VoiceFingerprint) async {
        await coordinator.retune(
            .voiceEdit(configID: configID, revision: configRevision, previousFingerprint: previousFingerprint))
    }

    static func clampedRequestsPerMinute(_ value: Int) -> Int {
        min(max(value, RequestsPerMinuteSetting.range.lowerBound), RequestsPerMinuteSetting.range.upperBound)
    }
}
