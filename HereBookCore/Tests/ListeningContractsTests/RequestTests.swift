import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSConfig
import TTSControl

@Suite struct SecretStoreTests {
    @Test func inMemoryStoreKeepsOneItemPerConfig() throws {
        let store = InMemorySecretStore()
        let first = SecretReference(configID: "a")
        let second = SecretReference(configID: "b")
        #expect(store.secrets(for: first) == nil)
        store.store(ConfigSecrets(primary: keyShapedText), for: first)
        store.store(ConfigSecrets(primary: "other", others: [.string("x")]), for: second)
        #expect(store.secrets(for: first)?.primary == keyShapedText)
        #expect(store.secrets(for: second)?.others.count == 1)
        store.store(ConfigSecrets(primary: "replaced"), for: first)
        #expect(store.secrets(for: first) == ConfigSecrets(primary: "replaced"))
        store.remove(first)
        store.remove(first)
        #expect(store.secrets(for: first) == nil)
        #expect(store.secrets(for: second) != nil)
    }

    @Test func storeCanBeUsedThroughTheProtocol() throws {
        let store: any SecretStore = InMemorySecretStore(configID: "a", key: keyShapedText)
        #expect(try store.secrets(for: SecretReference(configID: "a"))?.primary == keyShapedText)
        #expect(try store.secrets(for: SecretReference(configID: "missing")) == nil)
    }

    @Test func referenceNamesTheConfigAndNothingElse() {
        let reference = SecretReference(configID: "01K7ZZ4S2NJ15D0BCJK1X6EH7N")
        #expect("\(reference)" == "SecretReference(01K7ZZ4S2NJ15D0BCJK1X6EH7N)")
    }

    /// Two configs with one key share a ledger and a limiter (PLAN 6.5, 6.6): the
    /// fingerprint depends on the key and on nothing else.
    @Test func keyFingerprintNamesTheKeyWithoutRevealingIt() throws {
        let fingerprint = try #require(ConfigSecrets(primary: keyShapedText).keyFingerprint)
        #expect(fingerprint.count == 16)
        #expect(fingerprint.allSatisfy { $0.isHexDigit })
        #expect(!keyShapedText.contains(fingerprint))
        #expect(fingerprint != String(StableHash.sha256Hex(keyShapedText).prefix(16)))
        // The same key in another config, with other secrets beside it, pasted with a newline.
        #expect(ConfigSecrets(primary: " " + keyShapedText + "\n", others: [.string("x")]).keyFingerprint == fingerprint)
        #expect(ConfigSecrets(primary: keyShapedText.uppercased()).keyFingerprint != fingerprint)
        #expect(ConfigSecrets(primary: nil).keyFingerprint == nil)
        #expect(ConfigSecrets(primary: "  ").keyFingerprint == nil)
        // It is a name a diagnostic could carry, though it only ever goes in hashed.
        #expect(DiagnosticLabel(fingerprint) != nil)
    }
}

@Suite struct SynthesisRequestTests {
    static let text = "天地玄黄，宇宙洪荒。日月盈昃，辰宿列张。"

    @Test func requestTakesHostAndSessionFromTheGatesToken() throws {
        let fixture = GateFixture()
        let token = try #require(fixture.textToken())
        let request = SynthesisRequest(
            token: token, text: Self.text, config: GateFixture.config, secret: SecretReference(configID: GateFixture.configID))
        #expect(request.session.host == GateFixture.host)
        #expect(request.session.generation == token.session.rawValue)
        #expect(request.session == SessionKey(host: token.host, session: token.session))
        #expect(request.hostMatchesSession)
        #expect(request.network == .unrestricted)
        // Rule 5: idle timeout 10 s, no total timeout (`TextRequestTimeouts` has none).
        #expect(request.timeouts.idleSeconds == RetryDefaults.idleTimeoutSeconds)
    }

    @Test func checkAndTextShareOneSession() throws {
        let fixture = GateFixture()
        let permit = try #require(fixture.checkPermit())
        let probe = ProbeRequest(permit)
        let token = try #require(fixture.textToken())
        let request = SynthesisRequest(
            token: token, text: Self.text, config: GateFixture.config, secret: SecretReference(configID: GateFixture.configID))
        // The check proves the connection the text request then reuses (rule 2).
        #expect(probe.session == request.session)
        #expect(probe.connectTimeoutSeconds == 8)
        #expect(probe.answerTimeoutSeconds == 3)
        // One limit from the moment the check's task is resumed.
        #expect(probe.deadlineSeconds == 11)
    }

    @Test func aConfigForAnotherHostIsNoticed() throws {
        let fixture = GateFixture()
        let token = try #require(fixture.textToken())
        let elsewhere = AzureVoiceConfig(region: "eastasia", voice: "zh-CN-XiaoxiaoNeural")
        let request = SynthesisRequest(
            token: token, text: Self.text, config: elsewhere, secret: SecretReference(configID: GateFixture.configID))
        #expect(!request.hostMatchesSession)
    }

    @Test func requestNeverPrintsItsText() throws {
        let fixture = GateFixture()
        let token = try #require(fixture.textToken())
        let request = SynthesisRequest(
            token: token, text: Self.text, config: GateFixture.config, secret: SecretReference(configID: GateFixture.configID))
        var dumped = ""
        dump(request, to: &dumped)
        for printed in ["\(request)", String(describing: request), String(reflecting: request), dumped] {
            #expect(!printed.contains("天地"))
            #expect(!printed.contains("辰宿"))
            #expect(printed.contains("<\(Self.text.count) characters>"))
        }
        #expect(request.text == Self.text)
    }

    /// Wi-Fi-only downloads and Low Data Mode: the scheduler does not ask for a request the
    /// current network would refuse.
    @Test func allowanceIsCheckedAgainstThePathReport() {
        let wifi = NetworkPath.available(NetworkIdentity(primary: NetworkInterface(kind: .wifi, name: "en0")))
        let cellular = NetworkPath.available(NetworkIdentity(primary: NetworkInterface(kind: .cellular, name: "pdp_ip0")))
        let wifiOnly = NetworkAllowance(allowsCellular: false, allowsExpensive: false)
        let noLowData = NetworkAllowance(allowsConstrained: false)
        #expect(wifiOnly.isSatisfied(by: NetworkPathReport(path: wifi)))
        #expect(!wifiOnly.isSatisfied(by: NetworkPathReport(path: cellular, isExpensive: true)))
        #expect(!NetworkAllowance(allowsCellular: false).isSatisfied(by: NetworkPathReport(path: cellular)))
        // A personal hotspot is Wi-Fi and expensive.
        #expect(!wifiOnly.isSatisfied(by: NetworkPathReport(path: wifi, isExpensive: true)))
        #expect(noLowData.isSatisfied(by: NetworkPathReport(path: cellular, isExpensive: true)))
        #expect(!noLowData.isSatisfied(by: NetworkPathReport(path: wifi, isConstrained: true)))
        for report in [NetworkPathReport(path: wifi, isConstrained: true, isExpensive: true), NetworkPathReport(path: cellular)] {
            #expect(NetworkAllowance.unrestricted.isSatisfied(by: report))
        }
        // No network is not the allowance's business: the gate decides what happens then.
        #expect(wifiOnly.isSatisfied(by: NetworkPathReport(path: .none)))
        #expect(wifiOnly.isSatisfied(by: NetworkPathReport(path: .unknown, isExpensive: true)))
    }

    @Test func sessionKeysAreOrderedByHostAndGeneration() {
        let host = HostKey("WestUS.tts.speech.microsoft.com")
        #expect(SessionKey(host: host, generation: 3) == SessionKey(host: HostKey("westus.tts.speech.microsoft.com"), generation: 3))
        #expect(SessionKey(host: host, generation: 3) != SessionKey(host: host, generation: 4))
        #expect("\(SessionKey(host: host, generation: 3))" == "westus.tts.speech.microsoft.com#3")
    }
}

@Suite struct SynthesisCompletionTests {
    static let timing = SynthesisTiming(startedAt: 100, responseStartedAt: 100.2, firstByteAt: 100.3, finishedAt: 103)

    static func completion(_ report: AttemptReport, localFailure: LocalRequestFailure? = nil) -> SynthesisCompletion {
        SynthesisCompletion(report: report, localFailure: localFailure, timing: timing)
    }

    /// Every row of PLAN 6.7 "What an attempt costs" is reachable from what a provider reports.
    @Test func evidenceMapsOntoTheCostTable() {
        typealias Case = (AttemptReport, AttemptOutcome)
        let cases: [Case] = [
            (AttemptReport(urlErrorCode: -1009, requestStarted: false, bodyFullySent: false), .neverSent(.noPath)),
            (AttemptReport(urlErrorCode: -1003, requestStarted: false, bodyFullySent: false), .neverSent(.dns)),
            (AttemptReport(urlErrorCode: -1001, requestStarted: false, bodyFullySent: false), .neverSent(.connection)),
            (AttemptReport(urlErrorCode: -1202, requestStarted: false, bodyFullySent: false), .neverSent(.tls)),
            (AttemptReport(urlErrorCode: -1022, requestStarted: false, bodyFullySent: false), .neverSent(.policy)),
            (AttemptReport(urlErrorCode: -999, requestStarted: false, bodyFullySent: false, canceledByUs: true), .neverSent(.canceled)),
            (AttemptReport(urlErrorCode: -1005, requestStarted: true, bodyFullySent: false), .notFullySent),
            (AttemptReport(urlErrorCode: -1001, requestStarted: true, bodyFullySent: true), .possiblySent),
            (AttemptReport(urlErrorCode: -999, requestStarted: true, bodyFullySent: true, canceledByUs: true), .possiblySent),
            (AttemptReport(requestStarted: true, bodyFullySent: true, httpStatus: 429), .httpStatus(429)),
            (AttemptReport(requestStarted: true, bodyFullySent: true, httpStatus: 401), .httpStatus(401)),
            (AttemptReport(urlErrorCode: -1005, requestStarted: true, bodyFullySent: true, httpStatus: 200, bytesReceived: 7_200), .startedThenDropped),
            (AttemptReport(requestStarted: true, bodyFullySent: true, httpStatus: 200, bytesReceived: 90_000), .complete),
        ]
        for (report, expected) in cases {
            #expect(Self.completion(report).outcome() == expected)
        }
    }

    @Test func theAudioVerdictIsTheCallers() {
        let complete = AttemptReport(requestStarted: true, bodyFullySent: true, httpStatus: 200, bytesReceived: 2_736)
        let completion = Self.completion(complete)
        #expect(completion.outcome() == .complete)
        #expect(completion.outcome(audio: .whole) == .complete)
        #expect(completion.outcome(audio: .silentOrTooShort) == .silentAudio)
        // Decision 78: the transport saw this body end (the default `endOfBodyUnverified`
        // false: HTTP/2, HTTP/3 or a length), so a cut is the audio's verdict, not the link's.
        #expect(completion.outcome(audio: .cut) == .cutAudio)
        // Where only the audio could say whether the body ended, a cut stays a drop.
        var unverified = completion
        unverified.endOfBodyUnverified = true
        #expect(unverified.outcome(audio: .cut) == .startedThenDropped)
        #expect(unverified.outcome(audio: .whole) == .complete)
        // The verdict does not turn a rejected request into a silent or a cut one.
        let rejected = Self.completion(AttemptReport(requestStarted: true, bodyFullySent: true, httpStatus: 400))
        for verdict in ReceivedAudioVerdict.allCases {
            #expect(rejected.outcome(audio: verdict) == .httpStatus(400))
        }
        // A response the transport saw cut stays cut whatever its audio says.
        let dropped = Self.completion(AttemptReport(
            urlErrorCode: -1005, requestStarted: true, bodyFullySent: true, httpStatus: 200, bytesReceived: 7_200))
        for verdict in ReceivedAudioVerdict.allCases {
            #expect(dropped.outcome(audio: verdict) == .startedThenDropped)
        }
    }

    /// A 200 that ended without an error, whose audio was cut (no trailing silence): the
    /// gate and the ledger see a drop, and only the part the salvage kept is booked as
    /// received. Without the verdict the same answer would be a clean success.
    @Test func aCutVerdictReachesTheGateAndTheLedgerAsADrop() throws {
        let report = AttemptReport(requestStarted: true, bodyFullySent: true, httpStatus: 200, bytesReceived: 50_400)
        let completion = SynthesisCompletion(report: report, endOfBodyUnverified: true, networkProtocol: .http1, timing: Self.timing)
        let outcome = completion.outcome(audio: .cut)
        #expect(outcome == .startedThenDropped)
        #expect(AttemptClassifier.cost(of: outcome).characters == .unreceivedPartLost)

        let fixture = GateFixture(hasSucceededBefore: true)
        let token = try #require(fixture.textToken(characters: 40, counted: 100))
        let settled = fixture.gate.finishText(
            token, result: .dropped(keptCounted: 60, deliveredCharacters: 24), now: fixture.clock.now())
        let settlement = try #require(settled)
        #expect(settlement.outcome == .startedThenDropped)
        #expect(settlement.usage == RequestUsage(reserved: 100, received: 60, lost: 40))
        #expect(fixture.gate.state(for: GateFixture.configID, now: fixture.clock.now()) == .degraded)

        let whole = GateFixture(hasSucceededBefore: true)
        let wholeToken = try #require(whole.textToken(characters: 40, counted: 100))
        let clean = whole.gate.finishText(
            wholeToken, result: TextResult(outcome: completion.outcome(audio: .whole)), now: whole.clock.now())
        #expect(try #require(clean).usage == RequestUsage(reserved: 100, received: 100, lost: 0))
        #expect(whole.gate.state(for: GateFixture.configID, now: whole.clock.now()) == .healthy)
    }

    @Test func localFailuresAreNeverSent() {
        let nothingStarted = AttemptReport(requestStarted: false, bodyFullySent: false)
        #expect(Self.completion(nothingStarted, localFailure: .configUnusable).outcome() == .neverSent(.policy))
        #expect(Self.completion(nothingStarted, localFailure: .secretStoreUnavailable).outcome() == .neverSent(.canceled))
        #expect(Self.completion(nothingStarted, localFailure: .nothingToSay).outcome() == .neverSent(.canceled))
        #expect(Self.completion(nothingStarted, localFailure: .sessionRetired).outcome() == .neverSent(.canceled))
        #expect(Self.completion(nothingStarted, localFailure: .spendGuard).outcome() == .neverSent(.policy))
        for failure in LocalRequestFailure.allCases {
            let outcome = Self.completion(nothingStarted, localFailure: failure).outcome(audio: .silentOrTooShort)
            // Never sent: free, and the limiter slot comes back.
            let cost = AttemptClassifier.cost(of: outcome)
            #expect(cost.characters == .none)
            #expect(cost.refundsLimiterSlot)
        }
    }

    /// What the mapping is for: the gate shows an unusable config, and a request the DEBUG
    /// spend guard refused, as `configError` (nothing is asked again until an edit or a
    /// retry tap), and leaves the link alone for the failures that are not the config's.
    @Test func gateReactsToLocalFailuresAsDocumented() throws {
        let nothingStarted = AttemptReport(requestStarted: false, bodyFullySent: false)
        for failure in LocalRequestFailure.allCases {
            let fixture = GateFixture()
            let token = try #require(fixture.textToken())
            let outcome = Self.completion(nothingStarted, localFailure: failure).outcome()
            let settled = fixture.gate.finishText(token, result: TextResult(outcome: outcome), now: fixture.clock.now())
            let settlement = try #require(settled)
            #expect(settlement.refundLimiterSlot)
            #expect(settlement.usage == RequestUsage(reserved: 100, received: 0, lost: 0))
            let state = fixture.gate.state(for: GateFixture.configID, now: fixture.clock.now())
            #expect(state == ([.configUnusable, .spendGuard].contains(failure) ? .configError : .healthy))
        }
    }

    /// A Wi-Fi-only request refused on cellular says nothing about the path playback is
    /// using: the host stays trusted. A real "no path" still degrades it.
    @Test func aRequestRefusedByItsOwnAllowanceLeavesTheLinkAlone() throws {
        let refusedLocally = AttemptReport(urlErrorCode: -1009, requestStarted: false, bodyFullySent: false)
        for reason in NetworkUnavailableReason.allCases {
            let completion = SynthesisCompletion(report: refusedLocally, unavailableReason: reason, timing: Self.timing)
            #expect(completion.outcome() == (reason.isRequestRestriction ? .neverSent(.canceled) : .neverSent(.noPath)))
        }
        #expect(NetworkUnavailableReason.allCases.filter(\.isRequestRestriction)
            == [.requestForbidsCellular, .requestForbidsExpensive, .requestForbidsConstrained])
        #expect(Self.completion(refusedLocally).outcome() == .neverSent(.noPath))
        // The reason only re-sorts a request that never started for lack of a path.
        let dropped = SynthesisCompletion(
            report: AttemptReport(urlErrorCode: -1005, requestStarted: true, bodyFullySent: true),
            unavailableReason: .requestForbidsCellular, timing: Self.timing)
        #expect(dropped.outcome() == .possiblySent)

        func stateAfter(_ reason: NetworkUnavailableReason?) throws -> CloudState? {
            let fixture = GateFixture()
            let token = try #require(fixture.textToken())
            let completion = SynthesisCompletion(report: refusedLocally, unavailableReason: reason, timing: Self.timing)
            let settled = fixture.gate.finishText(token, result: TextResult(outcome: completion.outcome()), now: fixture.clock.now())
            #expect(try #require(settled).refundLimiterSlot)
            return fixture.gate.state(for: GateFixture.configID, now: fixture.clock.now())
        }
        #expect(try stateAfter(.requestForbidsCellular) == .healthy)
        #expect(try stateAfter(.requestForbidsConstrained) == .healthy)
        #expect(try stateAfter(.cellularDenied) == .degraded)
        #expect(try stateAfter(nil) == .degraded)
    }

    /// A portal or an intercepting proxy that answers 200 with a page: not audio, not a
    /// loss, not a verdict on the voice. It is the plan's interception case.
    @Test func a200ThatIsNotAudioIsAnInterceptedRequest() throws {
        #expect(ResponseHead(status: 200, contentType: "audio/mpeg").isAudio)
        #expect(ResponseHead(status: 200, contentType: "audio/x-wav").isAudio)
        #expect(ResponseHead(status: 200, contentType: "application/octet-stream").isAudio)
        // A missing header never throws away audio that was paid for.
        #expect(ResponseHead(status: 200).isAudio)
        #expect(!ResponseHead(status: 200, contentType: "text/html").isAudio)
        #expect(!ResponseHead(status: 200, contentType: "application/json").isAudio)

        let report = AttemptReport(requestStarted: true, bodyFullySent: true, httpStatus: 200, bytesReceived: 0)
        let page = SynthesisCompletion(report: report, responseIsNotAudio: true, timing: Self.timing)
        #expect(page.outcome() == .neverSent(.tls))
        // The decoder's verdict on bytes that were never forwarded does not matter.
        for verdict in ReceivedAudioVerdict.allCases {
            #expect(page.outcome(audio: verdict) == .neverSent(.tls))
        }
        let cost = AttemptClassifier.cost(of: page.outcome())
        #expect(cost.characters == .none)
        // An error status stays what it is.
        let rejected = SynthesisCompletion(
            report: AttemptReport(requestStarted: true, bodyFullySent: true, httpStatus: 403),
            responseIsNotAudio: true, timing: Self.timing)
        #expect(rejected.outcome() == .httpStatus(403))

        // On a config that never worked it looks like a wrong host: shown on the config.
        let fresh = GateFixture()
        let token = try #require(fresh.textToken())
        let settled = fresh.gate.finishText(token, result: TextResult(outcome: page.outcome()), now: fresh.clock.now())
        #expect(try #require(settled).usage == RequestUsage(reserved: 100, received: 0, lost: 0))
        #expect(fresh.gate.state(for: GateFixture.configID, now: fresh.clock.now()) == .configError)
        // On one that has worked, the link is doubted and a check comes first.
        let proven = GateFixture(hasSucceededBefore: true)
        let second = try #require(proven.textToken())
        _ = proven.gate.finishText(second, result: TextResult(outcome: page.outcome()), now: proven.clock.now())
        #expect(proven.gate.state(for: GateFixture.configID, now: proven.clock.now()) == .degraded)
    }

    @Test func timingGivesLatencyAndCleanSuccess() throws {
        let timing = Self.timing
        #expect(abs(timing.totalSeconds - 3) < 1e-9)
        #expect(abs(try #require(timing.firstByteSeconds) - 0.3) < 1e-9)
        #expect(SynthesisTiming(startedAt: 5, finishedAt: 6).firstByteSeconds == nil)
        #expect(SynthesisTiming(startedAt: 5, finishedAt: 4).totalSeconds == 0)
        // 3 s for 14 s of audio: clean at every speed up to 2x (the end of the range, which
        // was 3x); 3 s for 6 s is not at 2x.
        #expect(timing.deliveredFasterThanPlayback(audioSeconds: 14, rate: 1))
        #expect(timing.deliveredFasterThanPlayback(audioSeconds: 14, rate: 2))
        #expect(timing.deliveredFasterThanPlayback(audioSeconds: 6, rate: 1))
        #expect(!timing.deliveredFasterThanPlayback(audioSeconds: 6, rate: 2))
        #expect(!timing.deliveredFasterThanPlayback(audioSeconds: 0, rate: 1))
    }
}

/// The mapping from URLSession's task metrics to the evidence the gate is told, against
/// transaction metrics measured on this toolchain (loopback server, macOS 27.2).
@Suite struct TransportEvidenceTests {
    typealias Facts = TransactionFacts

    static func network(started: Bool, ended: Bool = false, roundTrip: TimeInterval? = nil) -> Facts {
        Facts(isNetworkLoad: true, requestStarted: started, requestEnded: ended, roundTripSeconds: roundTrip)
    }

    /// What a session with a URL cache adds in front of the real transaction: a lookup
    /// with every date set although nothing left the device.
    static let cacheLookup = Facts(isNetworkLoad: false, requestStarted: true, requestEnded: true, roundTripSeconds: 0.005)

    static func outcome(_ transactions: [Facts], error: Int? = nil, status: Int? = nil, canceled: Bool = false) -> AttemptOutcome {
        AttemptClassifier.classify(TransportEvidence.report(
            transactions: transactions, urlErrorCode: error, httpStatus: status, bytesReceived: 0, canceledByUs: canceled))
    }

    @Test func measuredEndingsFallInTheRightRowOfTheCostTable() {
        // Connection refused: one network transaction that never started a request.
        #expect(Self.outcome([Self.network(started: false)], error: -1004) == .neverSent(.connection))
        // The body left and no answer came; we canceled.
        #expect(Self.outcome([Self.network(started: true, ended: true)], error: -999, canceled: true) == .possiblySent)
        // The body left and the idle timeout ran out.
        #expect(Self.outcome([Self.network(started: true, ended: true)], error: -1001) == .possiblySent)
        // The connection went while the body was being written.
        #expect(Self.outcome([Self.network(started: true)], error: -1005) == .notFullySent)
        // The response was cut after half the body.
        #expect(Self.outcome([Self.network(started: true, ended: true, roundTrip: 0.4)], error: -1005, status: 200) == .startedThenDropped)
        #expect(Self.outcome([Self.network(started: true, ended: true, roundTrip: 0.4)], status: 200) == .complete)
        #expect(Self.outcome([Self.network(started: true, ended: true, roundTrip: 0.1)], status: 429) == .httpStatus(429))
        // No transaction at all (the task failed before any was made).
        #expect(Self.outcome([], error: -1009) == .neverSent(.noPath))
        #expect(Self.outcome([], error: -1001) == .neverSent(.connection))
    }

    /// The defect this type exists to rule out: a request that never left the device was
    /// booked as a loss of the whole request because a cache lookup looked like a send.
    @Test func aCacheLookupIsNotEvidenceOfSending() {
        let refused = [Self.cacheLookup, Self.network(started: false)]
        let report = TransportEvidence.report(
            transactions: refused, urlErrorCode: -1004, httpStatus: nil, bytesReceived: 0, canceledByUs: false)
        #expect(report == AttemptReport(urlErrorCode: -1004, requestStarted: false, bodyFullySent: false))
        #expect(AttemptClassifier.classify(report) == .neverSent(.connection))
        #expect(!TransportEvidence.wasResent(refused))
        #expect(Self.outcome([Self.cacheLookup, Self.network(started: false)], error: -1001) == .neverSent(.connection))
        // A load answered by a URLProtocol stub has no network transaction either.
        let stubbed = [Facts(isNetworkLoad: false, requestStarted: false, requestEnded: false)]
        #expect(Self.outcome(stubbed, error: -1005) == .neverSent(.connection))
        // The check's round trip is the network's, not the lookup's 5 ms.
        let answered = [Self.cacheLookup, Self.network(started: true, ended: true, roundTrip: 0.085)]
        #expect(TransportEvidence.roundTripSeconds(answered) == 0.085)
        #expect(TransportEvidence.roundTripSeconds([Self.cacheLookup]) == nil)
        #expect(TransportEvidence.roundTripSeconds([Self.network(started: true, ended: true, roundTrip: -0.001)]) == 0)
    }

    /// CFNetwork sending the POST a second time by itself is what rule 5 forbids; if it
    /// ever shows, the first attempt may have been synthesized.
    @Test func aRequestThatWasSentTwiceCountsAsSent() {
        let twice = [Self.network(started: true), Self.network(started: true)]
        #expect(TransportEvidence.wasResent(twice))
        #expect(Self.outcome(twice, error: -1005) == .possiblySent)
        #expect(!TransportEvidence.wasResent([Self.network(started: false), Self.network(started: true)]))
        #expect(!TransportEvidence.wasResent([Self.cacheLookup, Self.network(started: true, ended: true)]))
    }

    /// The facts the log shows come from the last transaction that started the request:
    /// the one the answer came over.
    @Test func theLastAttemptNamesTheConnectionAndTheProtocol() {
        let fresh = Facts(isNetworkLoad: true, requestStarted: true, requestEnded: true, networkProtocol: .http1)
        let reused = Facts(isNetworkLoad: true, requestStarted: true, requestEnded: true, reusedConnection: true, networkProtocol: .h2)
        #expect(TransportEvidence.lastAttempt([fresh, reused]) == reused)
        #expect(TransportEvidence.lastAttempt([reused, Self.network(started: false)]) == reused)
        #expect(TransportEvidence.lastAttempt([Self.cacheLookup]) == nil)
        #expect(TransportEvidence.lastAttempt([]) == nil)
    }

    @Test func protocolNamesAreSortedIntoTheFourKinds() {
        #expect(NetworkProtocol(protocolName: "http/1.1") == .http1)
        #expect(NetworkProtocol(protocolName: "HTTP/1.0") == .http1)
        #expect(NetworkProtocol(protocolName: "h2") == .h2)
        #expect(NetworkProtocol(protocolName: "h3") == .h3)
        #expect(NetworkProtocol(protocolName: "h3-29") == .h3)
        #expect(NetworkProtocol(protocolName: "spdy/3.1") == .other)
        #expect(NetworkProtocol(protocolName: "h2c") == .other)
        #expect(NetworkProtocol(protocolName: nil) == nil)
    }

    /// HTTP/1.x ends a body without a length by closing or by a last chunk that URLSession
    /// does not report missing; h2 and h3 end every stream in their framing.
    @Test func onlyAFramedProtocolOrALengthProvesTheEndOfABody() {
        #expect(TransportEvidence.endOfBodyUnverified(protocol: .http1, hasContentLength: false))
        #expect(!TransportEvidence.endOfBodyUnverified(protocol: .http1, hasContentLength: true))
        #expect(!TransportEvidence.endOfBodyUnverified(protocol: .h2, hasContentLength: false))
        #expect(!TransportEvidence.endOfBodyUnverified(protocol: .h3, hasContentLength: false))
        #expect(TransportEvidence.endOfBodyUnverified(protocol: .other, hasContentLength: false))
        #expect(TransportEvidence.endOfBodyUnverified(protocol: nil, hasContentLength: false))
        #expect(!TransportEvidence.endOfBodyUnverified(protocol: nil, hasContentLength: true))
    }

    @Test func reportCarriesStatusBytesAndCancel() {
        let report = TransportEvidence.report(
            transactions: [Self.network(started: true, ended: true, roundTrip: 0.3)], urlErrorCode: -999, httpStatus: 200,
            bytesReceived: 7_200, canceledByUs: true)
        #expect(report == AttemptReport(
            urlErrorCode: -999, requestStarted: true, bodyFullySent: true, httpStatus: 200, bytesReceived: 7_200,
            canceledByUs: true))
        #expect(!report.audioIsSilentOrTooShort)
        #expect(!report.audioIsCut)
    }
}

@Suite struct ProbeResultTests {
    @Test func transportFailuresSortIntoTheGatesResults() {
        let expected: [(Int, CheckResult)] = [
            (-1009, .noPath),
            (-1200, .certificateFailure), (-1202, .certificateFailure), (-1206, .certificateFailure),
            (-1000, .refusedByPolicy), (-1002, .refusedByPolicy), (-1022, .refusedByPolicy),
            (-1001, .noAnswer), (-1003, .noAnswer), (-1004, .noAnswer), (-1005, .noAnswer), (-999, .noAnswer),
            (-1199, .noAnswer), (-1207, .noAnswer),
        ]
        for (code, check) in expected {
            let result = ProbeResult.failed(urlErrorCode: code)
            #expect(result.check == check)
            #expect(result.urlErrorCode == code)
            // No transport failure passes a check.
            #expect(ReachabilityCheck.verdict(for: result.check) == .failed)
        }
        #expect(ProbeResult.failed(urlErrorCode: -1009, unavailableReason: .cellularDenied).unavailableReason == .cellularDenied)
    }

    @Test func answersCarryStatusAndRoundTrip() {
        let unauthorized = ProbeResult.answered(status: 401, roundTripSeconds: 0.085)
        #expect(unauthorized.check == .answered(status: 401, roundTripSeconds: 0.085))
        #expect(ReachabilityCheck.verdict(for: unauthorized.check) == .passed(roundTripSeconds: 0.085))
        #expect(ReachabilityCheck.verdict(for: ProbeResult.answered(status: 503, roundTripSeconds: 0.1).check) == .serverTrouble)
        #expect(ReachabilityCheck.verdict(for: ProbeResult.answered(status: 429, roundTripSeconds: 0.1).check) == .failed)
        // Metrics dates can come out of order by a rounding error; a round trip is never negative.
        #expect(ProbeResult.answered(status: 401, roundTripSeconds: -0.001).check == .answered(status: 401, roundTripSeconds: 0))
    }

    @Test func aPassedProbeOpensTheGateForText() throws {
        let fixture = GateFixture()
        let permit = try #require(fixture.checkPermit())
        let begun = fixture.gate.beginCheck(permit, now: fixture.clock.now())
        let token = try #require(begun)
        let result = ProbeResult.answered(status: 401, roundTripSeconds: 0.09)
        #expect(fixture.gate.finishCheck(token, result: result.check, now: fixture.clock.now()) == .passed(roundTripSeconds: 0.09))
        let action = fixture.gate.nextAction(
            for: GateFixture.configID, now: fixture.clock.now(), demand: GateFixture.playing, userSize: 300)
        guard case .sendText = action else {
            Issue.record("expected a text permit, got \(action)")
            return
        }
    }
}
