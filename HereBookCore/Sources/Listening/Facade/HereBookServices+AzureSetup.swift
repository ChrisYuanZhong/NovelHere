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
// 2. The DEBUG stub (`installOneOffStub`, `-HBVoiceListStub`): it answers, nothing is sent.
// 3. A `.voiceList` slot of the key's limiter (`SynthesisScheduler.oneOffSlot`), at most
//    5 s; none is `.busy`. The keyless region check takes none.
// 4. The sample's counted characters reserved on the key's usage ledger.
// 5. `AzureOneOffClient`, whose requests `RequestFactory` builds (the DEBUG spend guard
//    admits each keyed one there). A key typed in the setup is read from the
//    `TransientSecretStore` for that one call only.
// 6. The slot settled (refunded only when nothing was sent), the reservation settled as a
//    text request's is, and the answer mapped to `CloudCallFailure` (design-2 §7.2).
extension HereBookServices {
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
        BillableCounter.count(text: request.text, config: sampleConfig(request))
    }

    /// One sample of the draft voice at the request's speed (the voice editor's draft speed,
    /// 1× in the setup; one request, only when tapped). The
    /// whole answer is decoded to canonical PCM and must be audible, as a piece must; a 2xx
    /// that is not audible MP3 is `.badAudio`. Under the DEBUG stub nothing is sent: the
    /// on-device voice speaks the sample text.
    public func playSample(_ request: SampleRequest) async throws(CloudCallFailure) -> SampleAudio {
        try requireCloudConsent()
        let config = sampleConfig(request)
        #if DEBUG
            if let stub = oneOffStub { return try await stubbedSample(request, config: config, stub: stub) }
        #endif
        let counted = BillableCounter.count(text: request.text, config: config)
        var decoded: SampleAudio?
        let response = try await oneOffCloudCall(
            .sample(text: request.text, config: config), key: request.key, regionID: config.region, billable: counted,
            judge: { response in
                guard response.isSuccess else { return true }
                decoded = await Self.decodeSample(response.body, text: request.text, counted: counted)
                return decoded != nil
            }).response
        if let failure = CloudCallFailure.from(response, regionID: config.region, keyIsUnsaved: request.key.isUnsaved) {
            throw failure
        }
        guard let decoded else { throw .badAudio }
        return decoded
    }

    /// The draft as the sample sends it: at the request's speed (a Fixed Speed voice at 1×).
    private func sampleConfig(_ request: SampleRequest) -> AzureVoiceConfig {
        request.config.atSpeed(request.speed)
    }

    /// The sample's audio, or nil when it is not audible MP3.
    nonisolated static func decodeSample(_ body: Data, text: String, counted: Int) async -> SampleAudio? {
        guard !body.isEmpty else { return nil }
        let decoder = MP3StreamDecoder()
        guard let head = try? decoder.decode(body), let tail = try? decoder.finish() else { return nil }
        let analyzed = try? await PieceAnalyzer.analyze(
            bytes: DataByteSource(body), sentences: [AlignmentSentence(ttsText: text)])
        guard let analyzed, analyzed.decodeError == nil, !analyzed.isSilentOrTooShort else { return nil }
        return SampleAudio(samples: head + tail, countedCharacters: counted)
    }

    // MARK: - The one path (design-2 §7.4)

    /// What a keyed one-off call asks for.
    enum OneOffRequest: Sendable {
        case voiceList(host: String)
        case sample(text: String, config: AzureVoiceConfig)
    }

    /// Steps 3 to 6 of the path for a keyed call; the caller has checked the consent (step
    /// 1) and the stub (step 2). `judge` sees a 2xx before the usage is settled and says
    /// whether its audio was kept (a sample that is not audible is a loss, as a silent
    /// piece is). Throws only what happens before sending (no slot, a key that can't be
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
                }
            }
        #endif
        let fingerprint: String
        let reference: SecretReference
        var terms = KeyTerms()
        var transient: SecretReference?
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
                resetDay: stored.usageResetDay)
        }
        defer { if let transient { transientSecrets.release(transient) } }

        guard let slot = await scheduler.oneOffSlot(
            keyFingerprint: fingerprint, terms: terms, waitSeconds: Self.oneOffSlotWaitSeconds)
        else { throw Task.isCancelled ? .canceled : .busy }
        let reservation = billable > 0 ? await slot.ledger.reserve(billable: billable) : nil
        let client = oneOffClient
        let list: OneOffListAnswer
        switch request {
        case .voiceList(let host):
            list = await client.fetchVoiceList(host: host, secret: reference)
        case .sample(let text, let config):
            list = OneOffListAnswer(response: await client.fetchSample(text: text, config: config, secret: reference))
        }
        if list.response.mayHaveBeenSent { oneOffSent += 1 }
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
        if response.mayHaveBeenSent { oneOffSent += 1 }
        return response
    }

    func requireCloudConsent() throws(CloudCallFailure) {
        guard hasCloudConsent else { throw .needsConsent }
    }

    /// Requests the one-off client has handed to the network in this process (the
    /// setup, Refresh, the sample, the region check), for `-HBVerifyVoices`: it stays 0
    /// under the DEBUG stub and without consent.
    public var oneOffRequestsSent: Int { oneOffSent }

    /// Settles a reservation as a text request's is (PLAN 6.6): nothing is counted when
    /// nothing was sent or an error status answered; counted and used when the audio was
    /// kept; counted and lost otherwise (a sample that is not audible is a loss, as a
    /// silent piece is).
    nonisolated static func settleUsage(
        _ reservation: ReservationID, on ledger: UsageLedger, outcome: AttemptOutcome, kept: Bool
    ) async {
        switch AttemptClassifier.cost(of: outcome).characters {
        case .none: await ledger.release(reservation)
        case .used where kept: await ledger.commit(reservation)
        case .used, .wholeRequestLost, .unreceivedPartLost: await ledger.markLost(reservation)
        }
    }
}

/// The one-off calls as the facade makes them (design-2 §7.4 step 5): `AzureOneOffClient`
/// in the app (`AzureOneOffCalls`), a scripted network in tests
/// (`HereBookServices.Environment.makeOneOffClient`).
public protocol OneOffCloudCalling: Sendable {
    /// The keyed GET of `host`'s voice list, with the key of `secret`.
    func fetchVoiceList(host: String, secret: SecretReference) async -> OneOffListAnswer
    /// A sample of `config`'s voice with the key of `secret`.
    func fetchSample(text: String, config: AzureVoiceConfig, secret: SecretReference) async -> OneOffResponse
    /// The keyless GET of `host`'s voice list.
    func checkRegion(host: String) async -> OneOffResponse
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

    public func fetchSample(text: String, config: AzureVoiceConfig, secret: SecretReference) async -> OneOffResponse {
        await client.sample(text: text, config: config, secret: secret)
    }

    public func checkRegion(host: String) async -> OneOffResponse {
        await client.regionCheck(host: host)
    }
}

// MARK: - Add Voice and the editor (design-2 §7.7, §8)

extension HereBookServices {
    /// Page 3's Add: the voice saved through the import pipeline (`makeIReadNoteJSON`, then
    /// `previewConfigImport` and `commitConfigImport`: the key to the Keychain, the redacted
    /// row last), then its sizes and tier, then the configs pushed. Returns the new id.
    public func addAzureVoice(_ setup: AzureVoiceSetup) async throws(ConfigSaveFailure) -> String {
        let name = setup.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw .emptyName }
        let key = setup.key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CloudCallKey.canBeAHeader(key) else { throw .invalidKey }
        var config = setup.config
        config.serverRate = nil
        config.maxRequestCharacters = RequestSize.clamped(setup.laterRequestSize)
        let id = UUID().uuidString
        let json = config.makeIReadNoteJSON(name: name, secret: key, id: id)
        let saved: [String]
        do throws(ConfigImportFailure) {
            let preview = try previewConfigImport(json: json.serialized())
            saved = try await commitConfigImport(preview)
        } catch {
            throw ConfigSaveFailure(error)
        }
        guard saved == [id] else { throw .rejectedJSON }
        do throws(StorageError) {
            guard var row = try await database.cloudConfigs.config(id: id) else { throw .notFound }
            row.requestSize = RequestSize.clamped(setup.laterRequestSize)
            row.firstRequestSize = FirstRequestSize.clamped(setup.firstRequestSize)
            row.tier = setup.tier
            #if DEBUG
                // Under the stub the key is made up: the voice never plays (design-2 §16 item 7).
                if oneOffStub != nil { row.isEnabled = false }
            #endif
            try await database.cloudConfigs.update(row)
        } catch {
            await pushConfigs()
            throw .storage(error)
        }
        await pushConfigs()
        return id
    }

    /// One change of a saved voice: `saveAzureVoice` with that change alone.
    @discardableResult
    public func updateAzureVoice(id: String, _ edit: AzureVoiceEdit) async throws(ConfigSaveFailure) -> AzureVoiceEditResult {
        try await saveAzureVoice(id: id, AzureVoiceChanges(edits: [edit]))
    }

    /// The voice editor's draft, confirmed with its checkmark (design-2 §8.2, decision 46):
    /// every change in one write. The edits are applied in order to the stored config's
    /// JSON (regenerated with `makeIReadNoteJSON`, no key in it) and its `name` column, the
    /// sizes, tier, switch and speed to their columns; the key, `hasSucceededBefore` and the
    /// other columns stay. When the voice, speed, pitch, style, style strength, role,
    /// speaking language or quality end up different, the edit makes a new fingerprint
    /// (requests-6 decision 49: the speed counts): the config revision is raised, the row
    /// written once, the configs pushed once (their speeds reach the coordinator first),
    /// and then the coordinator is told, once for the whole draft (design-2 §8.3), so the
    /// current sentence restarts with the new settings when the edited voice is the one
    /// playing (by fingerprint, decision 52). A change that fails validation saves nothing.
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
        row.storedJSON = change.config.makeIReadNoteJSON(name: change.name, secret: nil, id: id, group: group)
        if let size = changes.requestSize { row.requestSize = RequestSize.clamped(size) }
        if let size = changes.firstRequestSize { row.firstRequestSize = FirstRequestSize.clamped(size) }
        if let tier = changes.tier { row.tier = tier }
        if let isEnabled = changes.isEnabled { row.isEnabled = isEnabled }
        if let speed = changes.speed { row.speed = PlaybackRate.normalized(speed) }
        // The fingerprints as playback asks for them: each at the config's own speed.
        let before = azure.atSpeed(stored.speed ?? PlaybackRate.normal).fingerprint
        let after = change.config.atSpeed(row.speed ?? PlaybackRate.normal).fingerprint
        let affectsAudio = before != after
        if affectsAudio { configRevision += 1 }
        do throws(StorageError) {
            try await database.cloudConfigs.update(row)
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

// MARK: - The DEBUG stub (`-HBVoiceListStub`, design-2 §7.4 step 2, §16 item 7)

#if DEBUG
    extension HereBookServices {
        /// Answers every one-off call from now on with `stub`, after the consent check and
        /// before anything else: nothing reaches the network (the sent count stays 0). Nil
        /// removes it.
        public func installOneOffStub(_ stub: OneOffStub?) {
            oneOffStub = stub
        }

        /// A sample under the stub: its error, or the on-device voice speaking the text at
        /// the request's speed.
        fileprivate func stubbedSample(
            _ request: SampleRequest, config: AzureVoiceConfig, stub: OneOffStub
        ) async throws(CloudCallFailure) -> SampleAudio {
            let answer = stub.sample()
            if let failure = CloudCallFailure.from(answer, regionID: config.region, keyIsUnsaved: request.key.isUnsaved) {
                throw failure
            }
            let voices = await environment.localVoices.installedVoices()
            let language = AzureVoiceConfig.language(fromVoice: config.voice) ?? config.effectiveLanguage
            guard let voice = LocalVoiceSelection.candidates(installed: voices, preferredID: nil, language: language).first
            else { throw .badAudio }
            let rate = request.speed
            do {
                let chunk = try await environment.localVoices.render(request.text, voiceID: voice.id, rate: rate)
                return SampleAudio(
                    samples: chunk.samples, countedCharacters: BillableCounter.count(text: request.text, config: config))
            } catch {
                throw .badAudio
            }
        }
    }

    /// The DEBUG answers of `-HBVoiceListStub` (design-2 §16 item 7): every one-off call is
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

        func sample() -> OneOffResponse {
            switch self {
            case .ok, .nonJSON: OneOffResponse(outcome: .complete, status: 200, contentType: "audio/mpeg")
            case .unauthorized, .offline, .busy, .dns: keyedFailure
            }
        }

        func regionCheck() -> OneOffResponse {
            switch self {
            case .offline: OneOffResponse(outcome: .neverSent(.noPath), urlErrorCode: -1009)
            case .ok, .unauthorized, .busy, .dns, .nonJSON: OneOffResponse(outcome: .httpStatus(401), status: 401)
            }
        }

        private var keyedFailure: OneOffResponse {
            switch self {
            case .unauthorized: OneOffResponse(outcome: .httpStatus(401), status: 401)
            case .offline: OneOffResponse(outcome: .neverSent(.noPath), urlErrorCode: -1009)
            case .busy: OneOffResponse(outcome: .httpStatus(429), status: 429, retryAfterSeconds: 60)
            case .dns: OneOffResponse(outcome: .neverSent(.dns), urlErrorCode: -1003)
            case .ok, .nonJSON: OneOffResponse(outcome: .complete, status: 200)
            }
        }
    }
#endif

// MARK: - Types

/// The region of the setup's page 1 (design-2 §7.2): a row of the table, or "Other
/// Region…" with a typed id (global cloud only).
public enum AzureRegionChoice: Sendable, Hashable {
    case listed(AzureRegion)
    case other(id: String)

    /// The region id: "eastasia", or the typed id trimmed.
    public var id: String {
        switch self {
        case .listed(let region): region.id
        case .other(let id): id.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// The speech host; nil for a typed id that is not lowercase letters and digits.
    public var host: String? {
        switch self {
        case .listed(let region): region.host
        case .other(let id): AzureRegion.otherRegionHost(id)
        }
    }

    var isOther: Bool {
        if case .other = self { true } else { false }
    }
}

/// Which key a one-off call uses: one typed in the setup and not saved yet, or a saved
/// config's (read from the Keychain by reference at send time, never into a view model).
/// Prints redacted.
public enum CloudCallKey: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    case unsaved(String)
    case config(id: String)

    var isUnsaved: Bool {
        if case .unsaved = self { true } else { false }
    }

    public var description: String {
        switch self {
        case .unsaved: "CloudCallKey.unsaved(<redacted>)"
        case .config(let id): "CloudCallKey.config(\(id))"
        }
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: ["key": description], displayStyle: .enum)
    }

    /// A key a request header can carry: visible ASCII only (an Azure key is 32 or 84
    /// letters and digits). Anything else is "This key has characters a key can't have."
    static func canBeAHeader(_ key: String) -> Bool {
        !key.isEmpty && key.unicodeScalars.allSatisfy { (0x21...0x7E).contains($0.value) }
    }
}

/// A region's voices as fetched (design-2 §7.4 "Cache"): the picker's list, kept in
/// `Application Support/VoiceLists/<host>.json` (public data, no key).
public struct AzureVoiceCatalog: Sendable, Equatable, Codable {
    public var host: String
    public var fetchedAt: Date
    public var voices: [AzureVoiceInfo]

    public init(host: String, fetchedAt: Date, voices: [AzureVoiceInfo]) {
        self.host = host
        self.fetchedAt = fetchedAt
        self.voices = voices
    }

    /// The voice the setup starts with (`AzureVoiceInfo.defaultVoice`).
    public var defaultVoice: AzureVoiceInfo? { AzureVoiceInfo.defaultVoice(in: voices) }

    public func voice(named shortName: String) -> AzureVoiceInfo? {
        voices.first { $0.shortName == shortName }
    }

    static func read(from file: URL) -> AzureVoiceCatalog? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(AzureVoiceCatalog.self, from: data)
    }

    /// Replaces the cached file; a write that fails leaves the previous one.
    func write(to file: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(self) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}

/// Play Sample's request (design-2 §7.5): the draft voice settings, the sample text and the
/// key. The facade sends it at the app's speed.
public struct SampleRequest: Sendable, Equatable {
    public var config: AzureVoiceConfig
    public var text: String
    public var key: CloudCallKey
    /// The speed the sample is spoken at (requests-6 decision 49): the voice editor's draft
    /// speed; 1× in the setup, where a new voice starts at 1×.
    public var speed: Double

    public init(config: AzureVoiceConfig, text: String, key: CloudCallKey, speed: Double = PlaybackRate.normal) {
        self.config = config
        self.text = text
        self.key = key
        self.speed = PlaybackRate.normalized(speed)
    }

    /// The fixed sample in the voice's language (design-2 §7.5): zh, en, ja, ko, fr, de
    /// and es, and the English one for any other multilingual voice; nil (no sample) for
    /// other monolingual voices.
    public static func text(for voice: AzureVoiceInfo) -> String? {
        let language = voice.locale.split(separator: "-").first.map { $0.lowercased() } ?? ""
        if let text = sampleTexts[language] { return text }
        return voice.isMultilingual ? sampleTexts["en"] : nil
    }

    static let sampleTexts: [String: String] = [
        "zh": "你好，我会用这个声音为你朗读。",
        "en": "Hello, I'll read your books in this voice.",
        "ja": "こんにちは。この声で本を読み上げます。",
        "ko": "안녕하세요. 이 목소리로 책을 읽어 드릴게요.",
        "fr": "Bonjour, je lirai vos livres avec cette voix.",
        "de": "Hallo, ich lese deine Bücher mit dieser Stimme vor.",
        "es": "Hola, leeré tus libros con esta voz.",
    ]
}

/// A decoded sample: canonical PCM (`CanonicalAudio`, 24 kHz mono), ready for the app's
/// `SamplePlayer`.
public struct SampleAudio: Sendable, Equatable {
    public var samples: [Float]
    /// What the request billed (`BillableCounter`).
    public var countedCharacters: Int

    public init(samples: [Float], countedCharacters: Int) {
        self.samples = samples
        self.countedCharacters = countedCharacters
    }

    public var duration: TimeInterval { CanonicalAudio.seconds(forSamples: samples.count) }
}

/// Page 3's Add (design-2 §7.7). Prints redacted.
public struct AzureVoiceSetup: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var name: String
    /// The key as typed (trimmed on use); it reaches only the Keychain.
    public var key: String
    /// The voice and options of page 2, with the region's host. Its `maxRequestCharacters`
    /// is replaced by `laterRequestSize`, and a speed in it is dropped.
    public var config: AzureVoiceConfig
    public var firstRequestSize: Int
    public var laterRequestSize: Int
    public var tier: ConfigTier

    public init(
        name: String, key: String, config: AzureVoiceConfig,
        firstRequestSize: Int = FirstRequestSize.defaultCharacters,
        laterRequestSize: Int = RequestSize.defaultCharacters, tier: ConfigTier = .unknown
    ) {
        self.name = name
        self.key = key
        self.config = config
        self.firstRequestSize = firstRequestSize
        self.laterRequestSize = laterRequestSize
        self.tier = tier
    }

    public var description: String { "AzureVoiceSetup(name: \(name), voice: \(config.voice), key: <redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["setup": description], displayStyle: .struct) }
}

/// One change of a saved voice's settings (design-2 §8.2). The sizes, tier and on switch
/// are columns: `AzureVoiceChanges` carries them with the edits.
public enum AzureVoiceEdit: Sendable, Equatable {
    /// Written to the `name` column and `_TTSName`.
    case name(String)
    /// Another voice of the region (`voiceChoices` gets its name and `display`). Options the
    /// new voice lacks are reset: style, style strength, role, speaking language, and the
    /// pitch for a Fixed Speed voice.
    case voice(AzureVoiceInfo, display: String)
    /// −50…+50 percent, 0 = the voice's own (no markup).
    case pitch(percent: Int)
    /// A style of the voice's `StyleList`; nil = No Style (the strength goes too).
    case style(String?)
    /// 0.1…2.0; nil = the default (1).
    case styleDegree(Double?)
    /// A role of the voice's `RolePlayList`; nil = No Role.
    case role(String?)
    /// A locale of the voice's speaking languages; nil = Automatic.
    case speakingLanguage(String?)
    /// An `X-Microsoft-OutputFormat` (Data Saver, Standard, High).
    case outputFormat(String)
}

extension AzureVoiceEdit {
    var isVoice: Bool {
        if case .voice = self { true } else { false }
    }
}

/// The voice editor's confirmed draft (decision 46), saved by `saveAzureVoice` in one write:
/// the edits in order (the voice first, so the options set after it are what stays), and
/// the columns that changed (nil keeps a column as stored).
public struct AzureVoiceChanges: Sendable, Equatable {
    public var edits: [AzureVoiceEdit]
    /// "Later Requests", clamped to `RequestSize.range`.
    public var requestSize: Int?
    /// "First Request", clamped to `FirstRequestSize.range`.
    public var firstRequestSize: Int?
    public var tier: ConfigTier?
    /// Use This Voice.
    public var isEnabled: Bool?
    /// The voice's own speed (requests-6 decision 49), `PlaybackRate.range`.
    public var speed: Double?

    public init(
        edits: [AzureVoiceEdit] = [], requestSize: Int? = nil, firstRequestSize: Int? = nil, tier: ConfigTier? = nil,
        isEnabled: Bool? = nil, speed: Double? = nil
    ) {
        self.edits = edits
        self.requestSize = requestSize
        self.firstRequestSize = firstRequestSize
        self.tier = tier
        self.isEnabled = isEnabled
        self.speed = speed
    }

    /// Nothing differs from the saved voice.
    public var isEmpty: Bool {
        edits.isEmpty && requestSize == nil && firstRequestSize == nil && tier == nil && isEnabled == nil && speed == nil
    }
}

/// What a saved change did.
public struct AzureVoiceEditResult: Sendable, Equatable {
    /// Options the new voice lacks were reset ("Some options were reset for this voice.").
    public var optionsReset: Bool
    /// The change made a new fingerprint: new audio for what is heard next.
    public var affectsAudio: Bool
    /// The voice whose stored audio (every speed of it) no config uses any more, for the
    /// earlier-audio row (design-2 §8.4: `audioSize(ofVoices:)`, `discardAudio(ofVoices:)`);
    /// nil when another config still uses it or the voice did not change.
    public var earlierVoice: VoiceFingerprint?

    public init(optionsReset: Bool = false, affectsAudio: Bool = false, earlierVoice: VoiceFingerprint? = nil) {
        self.optionsReset = optionsReset
        self.affectsAudio = affectsAudio
        self.earlierVoice = earlierVoice
    }
}

/// The editor's rules (design-2 §7.6, §8.2), pure.
enum AzureVoiceEditor {
    struct Change: Equatable {
        var config: AzureVoiceConfig
        var name: String
        var optionsReset = false
    }

    static let pitchRange = -50...50
    static let styleDegreeRange = 0.1...2.0

    static func apply(
        _ edit: AzureVoiceEdit, to config: AzureVoiceConfig, name: String, catalog: AzureVoiceCatalog?
    ) throws(ConfigSaveFailure) -> Change {
        var change = Change(config: config, name: name)
        switch edit {
        case .name(let new):
            let trimmed = new.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw .emptyName }
            change.name = trimmed
        case .voice(let voice, let display):
            if let catalog, catalog.voice(named: voice.shortName) == nil { throw .voiceNotListed }
            change.config.voice = voice.shortName
            change.config.voiceChoices = [AzureVoiceConfig.VoiceChoice(name: voice.shortName, display: display)]
            change.config.language = nil
            if let style = config.style, !voice.styles.contains(style) {
                change.config.style = nil
                change.config.styleDegree = nil
                change.optionsReset = true
            }
            if let role = config.role, !voice.roles.contains(role) {
                change.config.role = nil
                change.optionsReset = true
            }
            if let language = config.speakingLanguage,
               !voice.isMultilingual || !voice.speakingLanguages.contains(where: { $0.caseInsensitiveCompare(language) == .orderedSame }) {
                change.config.speakingLanguage = nil
                change.optionsReset = true
            }
            if voice.isFixedSpeed, config.pitch != nil {
                change.config.pitch = nil
                change.optionsReset = true
            }
        case .pitch(let percent):
            guard pitchRange.contains(percent) else { throw .invalidPitch }
            change.config.pitch = AzurePitch.text(percent: percent)
        case .style(let style):
            change.config.style = style?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            if change.config.style == nil { change.config.styleDegree = nil }
        case .styleDegree(let degree):
            change.config.styleDegree = degree.map { AzureStyleDegree.text(min(max($0, 0.1), 2.0)) }
        case .role(let role):
            change.config.role = role?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        case .speakingLanguage(let language):
            change.config.speakingLanguage = language?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        case .outputFormat(let format):
            change.config.outputFormat = format.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
                ?? AzureVoiceConfig.defaultOutputFormat
        }
        return change
    }
}

/// The pitch as `<prosody pitch>` takes it: a signed percentage ("+10%", "-5%").
public enum AzurePitch {
    /// "+10%" for 10, "-5%" for -5; nil for 0 (no markup).
    public static func text(percent: Int) -> String? {
        guard percent != 0 else { return nil }
        return percent > 0 ? "+\(percent)%" : "\(percent)%"
    }

    /// The percentage of a stored pitch ("+10%", "10%", "-5%"); 0 for none; nil for a
    /// pitch in another form (Hz, a named level), which the slider can't show.
    public static func percent(of text: String?) -> Int? {
        guard let text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return 0 }
        guard text.hasSuffix("%"), let value = Double(text.dropLast()) else { return nil }
        return Int(value.rounded())
    }
}

/// The style strength as `styledegree` takes it: one decimal in the POSIX form ("1.5").
public enum AzureStyleDegree {
    public static func text(_ degree: Double) -> String {
        let tenths = Int((degree * 10).rounded())
        return "\(tenths / 10).\(tenths % 10)"
    }

    /// The value of a stored strength; nil for none.
    public static func value(of text: String?) -> Double? {
        text.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    }
}

extension ConfigSaveFailure {
    init(_ failure: ConfigImportFailure) {
        switch failure {
        case .secretStoreFailed, .secretRemovalFailed: self = .secretStoreFailed
        case .storage(let error): self = .storage(error)
        case .invalidJSON, .notObjectOrArray, .noConfigs, .unreadableFile, .suspectedSecret: self = .rejectedJSON
        }
    }
}

/// The whole body of a sample, read as a piece's bytes are (`PieceAnalyzer`).
struct DataByteSource: PieceByteSource {
    let data: Data

    init(_ data: Data) {
        self.data = data
    }

    func read(at offset: Int, maxLength: Int) async throws -> Data {
        guard offset < data.count else { return Data() }
        let end = min(offset + maxLength, data.count)
        return data.subdata(in: data.startIndex + offset..<data.startIndex + end)
    }

    func progress() async -> PieceByteProgress {
        PieceByteProgress(availableBytes: data.count, hasEnded: true)
    }
}

extension String {
    fileprivate var nonEmpty: String? { isEmpty ? nil : self }
}
