import AudioCodec
import AzureTTS
import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningScheduler
import Storage
import TTSConfig
import TTSControl

// The Azure setup and the voice editor (design-2 §7, §8): the voice list of a region, Play
// Sample, Add Voice and the editor's changes. Every network call here goes through one
// path (`oneOffCloudCall`, design-2 §7.4), in this order:
//
// 1. Consent: without it `.needsConsent` is thrown before any request is built.
// 2. The DEBUG stub (`installOneOffStub`, `-NHVoiceListStub`): it answers, nothing is sent.
// 3. A `.voiceList` slot of the key's limiter (`SynthesisScheduler.oneOffSlot`), at most
//    5 s; none is `.busy`, or `.answeringAnotherRequest` on a server that answers one
//    request at a time. The keyless region check takes none.
// 4. The sample's counted characters reserved on the key's usage ledger.
// 5. `AzureOneOffClient`, whose requests `RequestFactory` builds (the DEBUG spend guard
//    admits each keyed one there). A key typed in the setup is read from the
//    `TransientSecretStore` for that one call only.
// 6. The slot settled (refunded only when nothing was sent), the reservation settled as a
//    text request's is, and the answer mapped to `CloudCallFailure` (design-2 §7.2).
extension NovelHereServices {
    /// How long a call waits for a slot of its key's limiter (design-2 §7.4 step 3).
    static let oneOffSlotWaitSeconds: TimeInterval = 5

    // MARK: - The voice list (design-2 §7.2, §7.4)

    /// Page 1's Next: the voice list of `region` with the typed `key` (one keyed request
    /// that bills nothing). On success the list is cached for the region's host and
    /// returned. A typed region whose host does not resolve is told apart from a network
    /// problem by a keyless check of a listed region (`eastus`), through the same path.
    public func fetchAzureVoices(region: AzureRegionChoice, key: String) async throws(CloudCallFailure) -> AzureVoiceCatalog {
        try requireCloudConsent()
        guard let host = region.host else { throw .noSuchRegion(regionID: region.id) }
        return try await voiceCatalog(host: host, regionID: region.id, isOtherRegion: region.isOther, key: .unsaved(key))
    }

    /// The voice picker's Refresh and the editor's fetch: the list of a saved config's
    /// region with its stored key (one request), cached as above.
    public func refreshAzureVoices(configID: String) async throws(CloudCallFailure) -> AzureVoiceCatalog {
        try requireCloudConsent()
        guard let config = storedConfigs.first(where: { $0.id == configID }), let azure = StoredConfigShape(config).azure
        else { throw .missingKey }
        return try await voiceCatalog(host: azure.host, regionID: azure.region, isOtherRegion: false, key: .config(id: configID))
    }

    /// The list last fetched for `host`, from `Application Support/VoiceLists/<host>.json`;
    /// nil when none was fetched or the file can't be read. Decoded off the main actor.
    public func cachedAzureVoices(host: String) async -> AzureVoiceCatalog? {
        let file = ApplicationSupportLayout(environment.applicationSupport).voiceList(host: host)
        return await Task.detached { AzureVoiceCatalog.read(from: file) }.value
    }

    private func voiceCatalog(
        host: String, regionID: String, isOtherRegion: Bool, key: CloudCallKey
    ) async throws(CloudCallFailure) -> AzureVoiceCatalog {
        let list = try await oneOffCloudCall(.voiceList(host: host), key: key, regionID: regionID)
        if let failure = CloudCallFailure.from(list.response, regionID: regionID, keyIsUnsaved: key.isUnsaved) {
            guard isOtherRegion, CloudCallFailure.isNameResolutionFailure(list.response) else { throw failure }
            // A typed region that does not resolve: does a listed region answer?
            let check = try await oneOffRegionCheck(host: AzureVoiceConfig.host(forRegion: "eastus"))
            if check.status != nil { throw .noSuchRegion(regionID: regionID) }
            throw CloudCallFailure.from(check, regionID: regionID, keyIsUnsaved: key.isUnsaved) ?? .cannotReach
        }
        if let failure = CloudCallFailure.voiceListFailure(body: list.response.body, voices: list.voices) { throw failure }
        let catalog = AzureVoiceCatalog(host: host, fetchedAt: environment.dates.now(), voices: list.voices ?? [])
        let file = ApplicationSupportLayout(environment.applicationSupport).voiceList(host: host)
        await Task.detached { catalog.write(to: file) }.value
        return catalog
    }

    // MARK: - Play Sample (design-2 §7.5)

    /// What `request` would bill: its text in the voice's markup at the request's speed
    /// (`BillableCounter`), for the footnote "Uses about %lld characters…".
    public func sampleCountedCharacters(_ request: SampleRequest) -> Int {
        sampleConfig(request).countedCharacters(for: request.text)
    }

    /// One sample of the draft voice at the request's speed (the voice editor's draft speed,
    /// 1× in the setup; one request, only when tapped). The
    /// whole answer is decoded to canonical PCM and must be valid audio, as a piece must
    /// (decision 81: whole MP3 frames and nothing else, however short or quiet); a 2xx that
    /// is not is `.badAudio`. Under the DEBUG stub nothing is sent: the
    /// on-device voice speaks the sample text.
    public func playSample(_ request: SampleRequest) async throws(CloudCallFailure) -> SampleAudio {
        try requireCloudConsent()
        let config = sampleConfig(request)
        #if DEBUG
            if let stub = oneOffStub { return try await stubbedSample(request, config: config, stub: stub) }
        #endif
        let counted = config.countedCharacters(for: request.text)
        var decoded: SampleAudio?
        let regionID = config.azure?.region ?? ""
        let response = try await oneOffCloudCall(
            .sample(text: request.text, config: config), key: request.key, regionID: regionID, billable: counted,
            judge: { response in
                guard response.isSuccess else { return true }
                decoded = Self.decodeSample(response.body, counted: counted)
                return decoded != nil
            }).response
        if let server = config.openAICompatible {
            if let failure = CloudCallFailure.fromOpenAICompatible(
                response, keyIsUnsaved: request.key.isUnsaved, sentKey: server.usesKey) {
                throw failure
            }
        } else if let failure = CloudCallFailure.from(response, regionID: regionID, keyIsUnsaved: request.key.isUnsaved) {
            throw failure
        }
        guard let decoded else { throw .badAudio }
        return decoded
    }

    /// Call before a sample or an on-device voice's preview plays, with a book that is heard
    /// paused: the audio session as the book's own Play would have it (Play with Other Apps,
    /// decision 151).
    public func activateAudioSessionForSample() async throws(PlaybackError) {
        try await coordinator.activateSessionForSample()
    }

    /// Call when a sample or an on-device voice's preview has ended or was stopped, unless
    /// another one starts: the audio of another app that it paused may go on. Nothing
    /// changes while a book holds the audio session.
    public func releaseAudioSessionAfterSample() async {
        await coordinator.releaseSessionAfterSample()
    }

    /// The draft as the sample sends it: at the request's speed (a Fixed Speed voice at 1×).
    private func sampleConfig(_ request: SampleRequest) -> CloudVoiceConfig {
        request.config.atSpeed(request.speed)
    }

    /// The sample's audio, or nil when its bytes are not valid audio: no whole MP3 frame,
    /// frames the decoder refused, or bytes outside the frames (decision 81's format check,
    /// `ReceivedAudioCheck`). A short or quiet sample plays.
    nonisolated static func decodeSample(_ body: Data, counted: Int) -> SampleAudio? {
        let decoder = MP3StreamDecoder()
        guard let head = try? decoder.decode(body), let tail = try? decoder.finish(),
              decoder.frames.frameCount > 0, decoder.strayByteCount == 0 else { return nil }
        return SampleAudio(samples: head + tail, countedCharacters: counted)
    }

    // MARK: - The one path (design-2 §7.4)

    /// What a keyed one-off call asks for.
    enum OneOffRequest: Sendable {
        case voiceList(host: String)
        case sample(text: String, config: CloudVoiceConfig)
        /// GET of an OpenAI-compatible server's list (`/models`, `/audio/voices`), on its
        /// host's limiter like every call; bills nothing.
        case openAICompatibleList(url: URL, baseURL: String, usesKey: Bool)

        /// An OpenAI-compatible server that takes no key: the call reads none, and its
        /// limiter and ledger are the server's (`OpenAICompatibleVoiceConfig.keylessFingerprint`).
        var keylessServer: String? {
            switch self {
            case .voiceList: nil
            case .sample(_, let config):
                config.openAICompatible.flatMap { $0.usesKey ? nil : $0.baseURL }
            case .openAICompatibleList(_, let baseURL, let usesKey): usesKey ? nil : baseURL
            }
        }
    }

    /// Steps 3 to 6 of the path for a keyed call; the caller has checked the consent (step
    /// 1) and the stub (step 2). `judge` sees a 2xx before the usage is settled and says
    /// whether its audio was kept (a sample that is not valid audio is a loss). Throws only what happens before sending (no slot, a key that can't be
    /// used); the answer itself is returned for the caller to map.
    func oneOffCloudCall(
        _ request: OneOffRequest, key: CloudCallKey, regionID: String, billable: Int = 0,
        judge: (OneOffResponse) async -> Bool = { _ in true }
    ) async throws(CloudCallFailure) -> OneOffListAnswer {
        try requireCloudConsent()
        #if DEBUG
            if let stub = oneOffStub {
                switch request {
                case .voiceList: return stub.voiceList()
                case .sample: return OneOffListAnswer(response: stub.sample())
                case .openAICompatibleList: return OneOffListAnswer(response: stub.openAICompatibleList())
                }
            }
        #endif
        let fingerprint: String
        let reference: SecretReference
        var terms = KeyTerms()
        var transient: SecretReference?
        if let server = request.keylessServer {
            // No key is read or sent: the server's own identity keeps its limiter and usage.
            fingerprint = OpenAICompatibleVoiceConfig.keylessFingerprint(baseURL: server)
            switch key {
            case .unsaved: reference = SecretReference(configID: "keyless")
            case .config(let id):
                reference = SecretReference(configID: id)
                if let stored = storedConfigs.first(where: { $0.id == id }) {
                    terms = KeyTerms(
                        requestsPerMinute: stored.requestsPerMinute ?? ProviderLimitDefaults.requestsPerMinute,
                        resetDay: stored.usageResetDay,
                        maxRequestsAtOnce: StoredConfigShape(stored).voice?.maxRequestsAtOnce)
                }
            }
        } else {
            switch key {
            case .unsaved(let typed):
                let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
                guard CloudCallKey.canBeAHeader(trimmed), let typedFingerprint = ConfigSecrets(primary: trimmed).keyFingerprint
                else { throw .invalidKey }
                fingerprint = typedFingerprint
                reference = transientSecrets.hold(trimmed)
                transient = reference
            case .config(let id):
                guard let stored = storedConfigs.first(where: { $0.id == id }), let storedFingerprint = stored.keyFingerprint
                else { throw .missingKey }
                fingerprint = storedFingerprint
                reference = SecretReference(configID: id)
                terms = KeyTerms(
                    requestsPerMinute: stored.requestsPerMinute ?? ProviderLimitDefaults.requestsPerMinute,
                    resetDay: stored.usageResetDay,
                    maxRequestsAtOnce: StoredConfigShape(stored).voice?.maxRequestsAtOnce)
            }
        }
        defer { if let transient { transientSecrets.release(transient) } }

        guard let slot = await scheduler.oneOffSlot(
            keyFingerprint: fingerprint, terms: terms, waitSeconds: Self.oneOffSlotWaitSeconds)
        else {
            if Task.isCancelled { throw .canceled }
            // The 5 s wait stays (owner question 28): a server that answers one request at a
            // time is said to be answering another, not to be busy.
            throw await scheduler.answersOneAtATime(keyFingerprint: fingerprint) ? .answeringAnotherRequest : .busy
        }
        let reservation = billable > 0 ? await slot.ledger.reserve(billable: billable) : nil
        let client = oneOffClient
        let list: OneOffListAnswer
        let host: String
        switch request {
        case .voiceList(let listHost):
            host = listHost
            list = await client.fetchVoiceList(host: listHost, secret: reference)
        case .sample(let text, let config):
            host = config.host
            list = OneOffListAnswer(response: await client.fetchSample(text: text, config: config, secret: reference))
        case .openAICompatibleList(let url, let baseURL, let usesKey):
            host = OpenAICompatibleVoiceConfig.origin(ofBaseURL: baseURL) ?? baseURL
            list = OneOffListAnswer(
                response: await client.fetchOpenAICompatibleList(url: url, usesKey: usesKey, secret: reference))
        }
        #if DEBUG
            if list.response.mayHaveBeenSent { oneOffSent += 1 }
        #endif
        // PLAN 6.7 rule 2: a success on the host is a trigger for the link the books use.
        if list.response.isSuccess { await scheduler.hostAnswered(host) }
        let kept = list.response.isSuccess ? await judge(list.response) : false
        slot.settle(refund: AttemptClassifier.cost(of: list.response.outcome).refundsLimiterSlot)
        if let reservation {
            await Self.settleUsage(reservation, on: slot.ledger, outcome: list.response.outcome, kept: kept)
        }
        return list
    }

    /// The keyless check of a listed region's host (design-2 §7.2's "no such region"):
    /// consent and the stub as every call, no slot, nothing billed.
    func oneOffRegionCheck(host: String) async throws(CloudCallFailure) -> OneOffResponse {
        try requireCloudConsent()
        #if DEBUG
            if let stub = oneOffStub { return stub.regionCheck() }
        #endif
        let response = await oneOffClient.checkRegion(host: host)
        #if DEBUG
            if response.mayHaveBeenSent { oneOffSent += 1 }
        #endif
        return response
    }

    func requireCloudConsent() throws(CloudCallFailure) {
        guard hasCloudConsent else { throw .needsConsent }
    }

    #if DEBUG
        /// Requests the one-off client has handed to the network in this process (the
        /// setup, Refresh, the sample, the region check), for `-NHVerifyVoices`: it stays 0
        /// under the DEBUG stub and without consent.
        public var oneOffRequestsSent: Int { oneOffSent }
    #endif

    /// Settles a reservation as a text request's is (PLAN 6.6): nothing is counted when
    /// nothing was sent or an error status answered; counted and used when the audio was
    /// kept; counted and lost otherwise.
    nonisolated static func settleUsage(
        _ reservation: ReservationID, on ledger: UsageLedger, outcome: AttemptOutcome, kept: Bool
    ) async {
        switch AttemptClassifier.cost(of: outcome).characters {
        case .none: await ledger.release(reservation)
        case .used where kept: await ledger.commit(reservation)
        case .used, .wholeRequestLost: await ledger.markLost(reservation)
        }
    }
}

/// The one-off calls as the facade makes them (design-2 §7.4 step 5): `AzureOneOffClient`
/// in the app (`AzureOneOffCalls`), a scripted network in tests
/// (`NovelHereServices.Environment.makeOneOffClient`).
public protocol OneOffCloudCalling: Sendable {
    /// The keyed GET of `host`'s voice list, with the key of `secret`.
    func fetchVoiceList(host: String, secret: SecretReference) async -> OneOffListAnswer
    /// A sample of `config`'s voice with the key of `secret` (none for an OpenAI-compatible
    /// voice that uses no key).
    func fetchSample(text: String, config: CloudVoiceConfig, secret: SecretReference) async -> OneOffResponse
    /// The keyless GET of `host`'s voice list.
    func checkRegion(host: String) async -> OneOffResponse
    /// GET of an OpenAI-compatible server's list (decision 96), with the key of `secret`
    /// when `usesKey`.
    func fetchOpenAICompatibleList(url: URL, usesKey: Bool, secret: SecretReference) async -> OneOffResponse
}

extension OneOffCloudCalling {
    /// A fake without OpenAI-compatible servers: nothing is sent.
    public func fetchOpenAICompatibleList(url: URL, usesKey: Bool, secret: SecretReference) async -> OneOffResponse {
        OneOffResponse(outcome: .neverSent(.policy), localFailure: .configUnusable)
    }
}

/// A voice list's answer: the response, and the voices of a 2xx answer that decoded.
public struct OneOffListAnswer: Sendable, Equatable {
    public var response: OneOffResponse
    public var voices: [AzureVoiceInfo]?

    public init(response: OneOffResponse, voices: [AzureVoiceInfo]? = nil) {
        self.response = response
        self.voices = voices
    }
}

/// `AzureOneOffClient` as the facade calls it.
public struct AzureOneOffCalls: OneOffCloudCalling {
    let client: AzureOneOffClient

    public init(_ client: AzureOneOffClient) {
        self.client = client
    }

    public func fetchVoiceList(host: String, secret: SecretReference) async -> OneOffListAnswer {
        let list = await client.voiceList(host: host, secret: secret)
        return OneOffListAnswer(response: list.response, voices: list.voices)
    }

    public func fetchSample(text: String, config: CloudVoiceConfig, secret: SecretReference) async -> OneOffResponse {
        await client.sample(text: text, config: config, secret: secret)
    }

    public func checkRegion(host: String) async -> OneOffResponse {
        await client.regionCheck(host: host)
    }

    public func fetchOpenAICompatibleList(url: URL, usesKey: Bool, secret: SecretReference) async -> OneOffResponse {
        await client.openAICompatibleList(url: url, usesKey: usesKey, secret: secret)
    }
}

// MARK: - Add Voice and the editor (design-2 §7.7, §8)

extension NovelHereServices {
    /// Page 3's Add: the key to the Keychain under a new id, then the row
    /// (`makeStoredJSON`, no key in it, with the sizes and tier), then the configs
    /// pushed. Returns the new id. A row that can't be written takes its key out of the
    /// Keychain again; a process killed in between leaves a key no row names, which the
    /// next launch removes (`removeOrphanedSecrets`).
    public func addAzureVoice(_ setup: AzureVoiceSetup) async throws(ConfigSaveFailure) -> String {
        #if DEBUG
            // Under the stub the key is made up: the voice never plays (design-2 §16 item 7).
            let isEnabled = oneOffStub == nil
        #else
            let isEnabled = true
        #endif
        return try await addAzureVoice(setup, id: UUID().uuidString, isEnabled: isEnabled)
    }

    /// `addAzureVoice` with the id given, the voice turned on or off as `isEnabled` says
    /// (tests, and the DEBUG `addFixtureVoices`, whose key is real also under the stub).
    func addAzureVoice(
        _ setup: AzureVoiceSetup, id: String, isEnabled: Bool = true
    ) async throws(ConfigSaveFailure) -> String {
        let name = setup.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw .emptyName }
        let key = setup.key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CloudCallKey.canBeAHeader(key) else { throw .invalidKey }
        var config = setup.config
        config.serverRate = nil
        config.maxRequestCharacters = RequestSize.clamped(setup.laterRequestSize)
        let secrets = ConfigSecrets(primary: key)
        let row = StoredCloudConfig(
            id: id, name: name, storedJSON: config.makeStoredJSON(name: name, id: id), isEnabled: isEnabled,
            tier: setup.tier, requestSize: config.maxRequestCharacters, keyFingerprint: secrets.keyFingerprint,
            firstRequestSize: FirstRequestSize.clamped(setup.firstRequestSize))
        let reference = SecretReference(configID: id)
        do throws(SecretStoreError) {
            try environment.secrets.store(secrets, for: reference)
        } catch {
            throw .secretStoreFailed
        }
        do throws(StorageError) {
            try await database.cloudConfigs.insert(row, knownSecrets: secrets)
        } catch {
            // A store that fails now keeps the key; the next launch removes it.
            try? environment.secrets.remove(reference)
            throw .storage(error)
        }
        await pushConfigs()
        return id
    }

    /// One change of a saved voice: `saveAzureVoice` with that change alone (tests).
    @discardableResult
    func updateAzureVoice(id: String, _ edit: AzureVoiceEdit) async throws(ConfigSaveFailure) -> AzureVoiceEditResult {
        try await saveAzureVoice(id: id, AzureVoiceChanges(edits: [edit]))
    }

    /// The voice editor's draft, confirmed with its checkmark (design-2 §8.2, decision 46):
    /// every change in one write. The edits are applied in order to the stored config's
    /// JSON (regenerated with `makeStoredJSON`, no key in it, its group kept) and its
    /// `name` column, the sizes, tier, switch and speed to their columns; the key,
    /// `hasSucceededBefore` and the other columns stay. The key is read from the Keychain
    /// so Storage can keep it out of the row (a name it was typed into): a Keychain that
    /// can't be read saves nothing (`.secretUnreadable`). When the voice, speed, pitch,
    /// style, style strength, role, speaking language or quality end up different, the edit
    /// makes a new fingerprint (requests-6 decision 49: the speed counts): the config
    /// revision is raised, the row written once, the configs pushed once (their speeds
    /// reach the coordinator first), and then the coordinator is told, once for the whole
    /// draft (design-2 §8.3), so the current sentence restarts with the new settings when
    /// the edited voice is the one playing (by fingerprint, decision 52). A change that
    /// fails validation saves nothing.
    @discardableResult
    public func saveAzureVoice(id: String, _ changes: AzureVoiceChanges) async throws(ConfigSaveFailure) -> AzureVoiceEditResult {
        let stored: StoredCloudConfig
        do throws(StorageError) {
            guard let row = try await database.cloudConfigs.config(id: id) else { throw .notFound }
            stored = row
        } catch .notFound {
            throw .notFound
        } catch {
            throw .storage(error)
        }
        guard let azure = StoredConfigShape(stored).azure else { throw .notAzure }
        var cached: AzureVoiceCatalog?
        if changes.edits.contains(where: \.isVoice) { cached = await cachedAzureVoices(host: azure.host) }
        var change = AzureVoiceEditor.Change(config: azure, name: stored.name)
        for edit in changes.edits {
            let next = try AzureVoiceEditor.apply(edit, to: change.config, name: change.name, catalog: cached)
            change = AzureVoiceEditor.Change(
                config: next.config, name: next.name, optionsReset: change.optionsReset || next.optionsReset)
        }
        var row = stored
        row.name = change.name
        let group = stored.storedJSON["ttsConfigGroup"]?.stringValue ?? "Azure"
        row.storedJSON = change.config.makeStoredJSON(name: change.name, id: id, group: group)
        if let size = changes.requestSize { row.requestSize = RequestSize.clamped(size) }
        if let size = changes.firstRequestSize { row.firstRequestSize = FirstRequestSize.clamped(size) }
        if let tier = changes.tier { row.tier = tier }
        if let isEnabled = changes.isEnabled { row.isEnabled = isEnabled }
        if let speed = changes.speed { row.speed = PlaybackRate.normalized(speed, in: AzureVoiceConfig.prosodyRateRange) }
        if let day = changes.usageResetDay { row.usageResetDay = Self.clampedResetDay(day) }
        // The fingerprints as playback asks for them: each at the config's own speed.
        let before = azure.atSpeed(stored.speed ?? PlaybackRate.normal).fingerprint
        let after = change.config.atSpeed(row.speed ?? PlaybackRate.normal).fingerprint
        let affectsAudio = before != after
        let secrets: ConfigSecrets?
        do throws(SecretStoreError) {
            secrets = try environment.secrets.secrets(for: SecretReference(configID: id))
        } catch {
            throw .secretUnreadable
        }
        if affectsAudio { configRevision += 1 }
        do throws(StorageError) {
            // A new usage day is the key's: written on its other configs in the same
            // transaction (owner question 24).
            try await database.cloudConfigs.update(
                row, knownSecrets: secrets ?? ConfigSecrets(), setsKeyUsageResetDay: changes.usageResetDay != nil)
        } catch {
            await pushConfigs()
            if affectsAudio { await retuneAfterEdit(configID: id, previousFingerprint: before) }
            throw .storage(error)
        }
        await pushConfigs()
        if affectsAudio { await retuneAfterEdit(configID: id, previousFingerprint: before) }
        let others = storedConfigs.filter { $0.id != id }.compactMap { StoredConfigShape($0).azure?.fingerprint }
        let leaving = affectsAudio && !before.isSameVoice(as: after) && !others.contains { $0.isSameVoice(as: before) }
        return AzureVoiceEditResult(
            optionsReset: change.optionsReset, affectsAudio: affectsAudio, earlierVoice: leaving ? before.ignoringRate : nil)
    }

    /// design-2 §8.3 as requests-6 §5.6 orders it, after the configs with the raised
    /// revision were pushed: the coordinator is told. When the edited voice is the one
    /// playing (the fingerprint before the edit is the current one: the edited config or a
    /// config with the same voice and speed), the current sentence restarts with the 20 →
    /// first → later ladder; paused on it, at the next Play; otherwise only the revision is
    /// recorded. Its demand carries the revision, and the scheduler planned no new text
    /// while the configs and the demand had different revisions. A row that can't be
    /// written still pushed the unchanged configs with that revision, so the two always
    /// meet.
    private func retuneAfterEdit(configID: String, previousFingerprint: VoiceFingerprint) async {
        await coordinator.retune(
            .voiceEdit(configID: configID, revision: configRevision, previousFingerprint: previousFingerprint))
    }
}

// MARK: - The DEBUG stub (`-NHVoiceListStub`, design-2 §7.4 step 2, §16 item 7)

#if DEBUG
    extension NovelHereServices {
        /// Answers every one-off call from now on with `stub`, after the consent check and
        /// before anything else: nothing reaches the network (the sent count stays 0). Nil
        /// removes it.
        public func installOneOffStub(_ stub: OneOffStub?) {
            oneOffStub = stub
        }

        /// A sample under the stub: its error, or the on-device voice speaking the text at
        /// the request's speed.
        fileprivate func stubbedSample(
            _ request: SampleRequest, config: CloudVoiceConfig, stub: OneOffStub
        ) async throws(CloudCallFailure) -> SampleAudio {
            let answer = stub.sample()
            if let failure = CloudCallFailure.from(
                answer, regionID: config.azure?.region ?? "", keyIsUnsaved: request.key.isUnsaved) {
                throw failure
            }
            let voices = await environment.localVoices.installedVoices()
            let language = config.azure.map { AzureVoiceConfig.language(fromVoice: $0.voice) ?? $0.effectiveLanguage }
                ?? (request.text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) } ? "zh-CN" : "en-US")
            guard let voice = LocalVoiceSelection.candidates(installed: voices, preferredID: nil, language: language).first
            else { throw .badAudio }
            let rate = request.speed
            do {
                let chunk = try await environment.localVoices.render(request.text, voiceID: voice.id, rate: rate)
                return SampleAudio(samples: chunk.samples, countedCharacters: config.countedCharacters(for: request.text))
            } catch {
                throw .badAudio
            }
        }
    }

    /// The DEBUG answers of `-NHVoiceListStub` (design-2 §16 item 7): every one-off call is
    /// answered here and nothing is sent.
    public enum OneOffStub: Sendable, Equatable {
        /// Every voice list is `voices`; a sample is spoken by the on-device voice; the
        /// region check answers 401, as Azure does without a key.
        case ok(voices: [AzureVoiceInfo])
        /// Every keyed call answers 401.
        case unauthorized
        /// Every call finds no network path (-1009).
        case offline
        /// Every keyed call answers 429.
        case busy
        /// Voice lists and samples don't resolve (-1003); the region check answers 401, so
        /// a typed region reads as "no such region".
        case dns
        /// Every voice list is a 200 HTML page (a captive portal).
        case nonJSON

        func voiceList() -> OneOffListAnswer {
            switch self {
            case .ok(let voices):
                OneOffListAnswer(
                    response: OneOffResponse(outcome: .complete, status: 200, contentType: "application/json"),
                    voices: voices)
            case .nonJSON:
                OneOffListAnswer(
                    response: OneOffResponse(
                        outcome: .complete, status: 200, contentType: "text/html",
                        body: Data("<html><body>Sign in</body></html>".utf8)),
                    voices: nil)
            case .unauthorized, .offline, .busy, .dns:
                OneOffListAnswer(response: keyedFailure)
            }
        }

        /// An OpenAI-compatible server's list: a model list of one model, or the keyed
        /// failures.
        func openAICompatibleList() -> OneOffResponse {
            switch self {
            case .ok:
                OneOffResponse(
                    outcome: .complete, status: 200, contentType: "application/json",
                    body: Data(#"{"object":"list","data":[{"id":"tts-1","object":"model"}]}"#.utf8))
            case .nonJSON:
                OneOffResponse(
                    outcome: .complete, status: 200, contentType: "text/html",
                    body: Data("<html><body>Sign in</body></html>".utf8))
            case .unauthorized, .offline, .busy, .dns: keyedFailure
            }
        }

        func sample() -> OneOffResponse {
            switch self {
            case .ok, .nonJSON: OneOffResponse(outcome: .complete, status: 200, contentType: "audio/mpeg")
            case .unauthorized, .offline, .busy, .dns: keyedFailure
            }
        }

        func regionCheck() -> OneOffResponse {
            switch self {
            case .offline: OneOffResponse(outcome: .neverSent(.noPath), urlErrorCode: URLError.Code.notConnectedToInternet.rawValue)
            case .ok, .unauthorized, .busy, .dns, .nonJSON: OneOffResponse(outcome: .httpStatus(401), status: 401)
            }
        }

        private var keyedFailure: OneOffResponse {
            switch self {
            case .unauthorized: OneOffResponse(outcome: .httpStatus(401), status: 401)
            case .offline: OneOffResponse(outcome: .neverSent(.noPath), urlErrorCode: URLError.Code.notConnectedToInternet.rawValue)
            case .busy: OneOffResponse(outcome: .httpStatus(429), status: 429, retryAfterSeconds: 60)
            case .dns: OneOffResponse(outcome: .neverSent(.dns), urlErrorCode: URLError.Code.cannotFindHost.rawValue)
            case .ok, .nonJSON: OneOffResponse(outcome: .complete, status: 200)
            }
        }
    }
#endif
