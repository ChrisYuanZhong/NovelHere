import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSConfig
import TTSControl

@Suite struct DiagnosticLabelTests {
    @Test(arguments: [
        "westus.tts.speech.microsoft.com", "southeastasia.tts.speech.azure.cn",
        "zh-CN-XiaoxiaoNeural", "zh-CN-XiaoxiaoMultilingualNeural", "zh-CN-Xiaochen:DragonHDLatestNeural",
        "audio-24khz-48kbitrate-mono-mp3", "com.apple.voice.compact.zh-CN.Tingting",
        "com.apple.ttsbundle.siri_Li-mu_zh-CN_compact", "NSURLErrorDomain", "en0", "a",
        "6F9619FF-8B86-D011-B42D-00C04FC964FF",
    ])
    func machineNamesAreLabels(name: String) throws {
        let label = try #require(DiagnosticLabel(name))
        #expect(label.text == name)
        #expect("\(label)" == name)
        #expect(DiagnosticLabel(orHashOf: name) == label)
    }

    @Test(arguments: [
        "", "天地玄黄", "It was a dark and stormy night.", "two words", "第一章", "naïve",
        "tab\there", "line\nbreak", "a/b", "a=b", "user@example.com", "50%", "#abc", "quoted\"text\"",
        String(repeating: "a", count: 65),
    ])
    func proseAndPunctuationAreNotLabels(text: String) {
        #expect(DiagnosticLabel(text) == nil)
    }

    @Test func keyShapedTextIsNotALabel() {
        #expect(DiagnosticLabel(keyShapedText) == nil)
        #expect(DiagnosticLabel("key-" + keyShapedText) == nil)
        #expect(DiagnosticLabel(keyShapedText.uppercased()) == nil)
        // A ULID config id and a full SHA-256 are the same shape.
        #expect(DiagnosticLabel("01K7ZZ4S2NJ15D0BCJK1X6EH7N") == nil)
        #expect(DiagnosticLabel(StableHash.sha256Hex("anything")) == nil)
        // Nineteen with a digit pass, twenty do not; letters alone may run longer.
        #expect(DiagnosticLabel("a1" + String(repeating: "b", count: 17)) != nil)
        #expect(DiagnosticLabel("a1" + String(repeating: "b", count: 18)) == nil)
        #expect(DiagnosticLabel(String(repeating: "b", count: 40)) != nil)
        // A separator ends a run.
        #expect(DiagnosticLabel("a1b2c3d4e5.a1b2c3d4e5.a1b2c3d4e5") != nil)
    }

    @Test func anythingCanGoInHashed() throws {
        for value in [keyShapedText, "天地玄黄，宇宙洪荒。", "01K7ZZ4S2NJ15D0BCJK1X6EH7N", ""] {
            let label = DiagnosticLabel.hashed(value)
            #expect(label.text.count == 9)
            #expect(label.text.hasPrefix("#"))
            #expect(label.text == "#" + StableHash.sha256Hex(value).prefix(8))
            #expect(label == DiagnosticLabel.hashed(value))
            if !value.isEmpty { #expect(!label.text.contains(value.prefix(4))) }
            // A hashed label is a label: it survives being read back.
            #expect(try #require(DiagnosticLabel(label.text)) == label)
            #expect(DiagnosticLabel(orHashOf: value) == label)
        }
        #expect(DiagnosticLabel.hashed("a") != DiagnosticLabel.hashed("b"))
    }

    @Test func decodingAppliesTheSameTest() throws {
        let decoder = JSONDecoder()
        let name = try decoder.decode(DiagnosticLabel.self, from: Data(#""westus.tts.speech.microsoft.com""#.utf8))
        #expect(name.text == "westus.tts.speech.microsoft.com")
        let secret = try decoder.decode(DiagnosticLabel.self, from: Data("\"\(keyShapedText)\"".utf8))
        #expect(secret == .hashed(keyShapedText))
        let prose = try decoder.decode(DiagnosticLabel.self, from: Data(#""天地玄黄，宇宙洪荒。""#.utf8))
        #expect(prose == .hashed("天地玄黄，宇宙洪荒。"))
        let hashed = DiagnosticLabel.hashed("config")
        #expect(try decoder.decode(DiagnosticLabel.self, from: JSONEncoder().encode(hashed)) == hashed)
    }
}

@Suite struct DiagnosticEventTests {
    static let timing = SynthesisTiming(startedAt: 10, responseStartedAt: 10.2, firstByteAt: 10.25, finishedAt: 12)

    /// A request that was lost, settled by a real gate.
    static func requestEvent() throws -> RequestDiagnostic {
        let fixture = GateFixture()
        let token = try #require(fixture.textToken(characters: 40, counted: 100))
        let completion = SynthesisCompletion(
            report: AttemptReport(urlErrorCode: -1005, requestStarted: true, bodyFullySent: true, httpStatus: 200, bytesReceived: 7_200),
            hints: ServerHints(retryAfter: 30), bodyFraming: .chunked, wasResent: true, reusedConnection: true,
            networkProtocol: .http1, timing: timing)
        let result = TextResult.dropped(deliveredCharacters: 12)
        #expect(completion.outcome() == result.outcome)
        let settled = fixture.gate.finishText(token, result: result, now: fixture.clock.now())
        let settlement = try #require(settled)
        return RequestDiagnostic(
            configID: "01K7ZZ4S2NJ15D0BCJK1X6EH7N", session: SessionKey(host: token.host, session: token.session),
            purpose: .interactive, characters: 40, completion: completion, settlement: settlement,
            audio: ReceivedAudioDiagnostic(
                transferEnd: .broken, check: .strayBytes, frames: 25, audioSeconds: 0.6004, strayBytes: 112))
    }

    /// One event of every kind, with every optional filled. The switch has no default: a
    /// new case does not compile until it has a sample here.
    static func sample(_ kind: DiagnosticEvent.Kind) throws -> DiagnosticEvent {
        let session = SessionKey(host: GateFixture.host, generation: 7)
        switch kind {
        case .request:
            return .request(try requestEvent())
        case .check:
            return .check(CheckDiagnostic(
                request: ProbeRequest(session: session), isForced: true,
                result: ProbeResult(check: .answered(status: 401, roundTripSeconds: 0.09), urlErrorCode: -1001, unavailableReason: .vpnInactive)))
        case .cloudState:
            return .cloudState(CloudStateDiagnostic(
                configID: "01K7ZZ4S2NJ15D0BCJK1X6EH7N", from: .healthy, to: .rateLimited(until: 90, consecutive: 2)))
        case .networkPath:
            let identity = NetworkIdentity(primary: NetworkInterface(kind: .cellular, name: "pdp_ip0"), networkToken: "gateway", vpnActive: true)
            return .networkPath(PathDiagnostic(NetworkPathReport(
                path: .available(identity), isConstrained: true, isExpensive: true, unavailableReason: .cellularDenied)))
        case .lifecycle:
            return .lifecycle(LifecycleDiagnostic(
                .sessionActivationFailed, code: 561_015_905, seconds: 3_600, route: [.bluetoothA2DP, .carAudio],
                previousRoute: [.carAudio], source: 2, attempt: 3))
        case .playback:
            return .playback(PlaybackDiagnostic(.rateChanged, value: 1.5))
        case .storage:
            return .storage(StorageDiagnostic(.writeFailed, count: 1, bytes: 41_040, code: 28))
        case .startup:
            return .startup(StartupDiagnostic(
                trace: 42, kind: .retune, stage: .permitGranted, milliseconds: 1_234, characters: 20,
                waitedFor: [.waitingForCheck, .textInFlight]))
        case .intent:
            return .intent(IntentDiagnostic(
                .continueListening, option: .lastParagraph, outcome: .failed, failure: .sessionActivationFailed,
                code: 561_015_905, milliseconds: 5_000, inForeground: true))
        case .font:
            return .font(FontDiagnostic(
                .matchEnded, family: 3, trigger: .launchReaderFont, network: .cellularOnly, outcome: .failed,
                failure: .wifiRequired, milliseconds: 2_600, bytes: 66_061_376))
        }
    }

    /// PLAN 12: "no book text, no key". There is no field either could be put in.
    @Test(arguments: DiagnosticEvent.Kind.allCases)
    func noPayloadHasAStringField(kind: DiagnosticEvent.Kind) throws {
        let event = try Self.sample(kind)
        #expect(event.kind == kind)
        #expect(stringFields(in: event) == [])
    }

    /// The walk above does find what it is meant to rule out.
    @Test func theWalkFindsStringsWhereverTheyHide() {
        struct Leaky {
            var label = DiagnosticLabel.hashed("fine")
            var count = 3
            var note: String? = nil
            var nested = Nested()
        }
        struct Nested {
            var names = ["a"]
            var state = CloudStateDiagnostic.State.healthy
        }
        #expect(stringFields(in: Leaky()) == [".note", ".nested.names"])
    }

    @Test func eventsSurviveEncodingAndNameNoIdentifier() throws {
        for kind in DiagnosticEvent.Kind.allCases {
            let event = try Self.sample(kind)
            let data = try JSONEncoder().encode(event)
            #expect(try JSONDecoder().decode(DiagnosticEvent.self, from: data) == event)
            let json = String(decoding: data, as: UTF8.self)
            #expect(!json.contains("01K7ZZ4S2NJ15D0BCJK1X6EH7N"))
            #expect(json.contains("\"\(kind.rawValue)\""))
        }
    }

    @Test func sessionSignalsSurviveExportAndOlderEntriesRemainReadable() throws {
        typealias Configuration = LifecycleDiagnostic.SessionOperation.Configuration
        let before = Configuration(category: "Playback", mode: "Default", options: 0,
                                   otherPlaying: false, primaryPlaying: false)
        let after = Configuration(category: "Playback", mode: "Default", options: 1,
                                  otherPlaying: true, primaryPlaying: false)
        var entry = LifecycleDiagnostic(.sessionOperation)
        entry.sessionOperation = .init(stage: .activate, before: before, after: after, applicationState: 0, error: nil)
        let data = try JSONEncoder().encode(entry)
        #expect(try JSONDecoder().decode(LifecycleDiagnostic.self, from: data) == entry)
        let old = Configuration(category: "Playback", mode: "Default", options: 0)
        let oldData = try JSONEncoder().encode(old)
        #expect(try JSONDecoder().decode(Configuration.self, from: oldData).primaryPlaying == nil)
    }

    @Test func engineStartKeepsErrorCodesWithoutDescriptions() throws {
        let cause = NSError(domain: NSOSStatusErrorDomain, code: 42,
                            userInfo: [NSLocalizedDescriptionKey: "private device name"])
        let error = NSError(domain: "AVFAudio", code: 7, userInfo: [NSUnderlyingErrorKey: cause])
        var entry = LifecycleDiagnostic(.engineStartAttempt, code: error.code, mixes: true)
        entry.engineStart = .init(previousStarts: 1, sampleRate: 48000, channels: 2,
                                  otherPlaying: true, primaryPlaying: true, error: error)
        let data = try JSONEncoder().encode(entry)
        #expect(try JSONDecoder().decode(LifecycleDiagnostic.self, from: data) == entry)
        #expect(entry.engineStart?.underlyingCode == 42)
        #expect(!String(decoding: data, as: UTF8.self).contains("private device name"))
    }

    /// Decision 68's two lifecycle events, with their codes.
    @Test func listeningClearedAndRemoteCommandIgnoredRoundTrip() throws {
        for event in [
            DiagnosticEvent.lifecycle(LifecycleDiagnostic(.listeningCleared, code: 3)),
            .lifecycle(LifecycleDiagnostic(.remoteCommandIgnored, code: 1, route: [.carAudio])),
        ] {
            let data = try JSONEncoder().encode(event)
            #expect(try JSONDecoder().decode(DiagnosticEvent.self, from: data) == event)
        }
        #expect(LifecycleDiagnostic.Event.listeningCleared.rawValue == "listeningCleared")
        #expect(LifecycleDiagnostic.Event.remoteCommandIgnored.rawValue == "remoteCommandIgnored")
    }

    @Test func requestEventCarriesOutcomeStatusRetryAfterAndLatency() throws {
        let event = try Self.requestEvent()
        #expect(event.config == .hashed("01K7ZZ4S2NJ15D0BCJK1X6EH7N"))
        #expect(event.host.text == "westus.tts.speech.microsoft.com")
        #expect(event.purpose == .interactive)
        #expect(event.characters == 40)
        #expect(event.outcome == .startedThenDropped)
        #expect(event.status == 200)
        #expect(event.urlErrorCode == -1005)
        #expect(!event.canceledByUs)
        #expect(event.bytesReceived == 7_200)
        #expect(event.retryAfterSeconds == 30)
        #expect(abs(try #require(event.firstByteSeconds) - 0.25) < 1e-9)
        #expect(abs(event.totalSeconds - 2) < 1e-9)
        // The three ledger figures of PLAN 6.6: a broken transfer keeps nothing (decision 81).
        #expect(event.reservedCounted == 100)
        #expect(event.receivedCounted == 0)
        #expect(event.lostCounted == 100)
    }

    /// The facts that tell a link's failures apart in the log: "-1005 on a reused HTTP/1.1
    /// connection", "sent twice", "a body that ended where the connection closed".
    @Test func requestEventCarriesTheTransportFacts() throws {
        let lost = try Self.requestEvent()
        #expect(lost.wasResent)
        #expect(lost.reusedConnection)
        #expect(lost.networkProtocol == .http1)
        #expect(lost.bodyFraming == .chunked)

        let fixture = GateFixture()
        let token = try #require(fixture.textToken(characters: 40, counted: 100))
        let completion = SynthesisCompletion(
            report: AttemptReport(requestStarted: true, bodyFullySent: true, httpStatus: 200, bytesReceived: 50_400),
            bodyFraming: .connectionClose, networkProtocol: .http1, timing: Self.timing)
        let settled = fixture.gate.finishText(token, result: .complete(), now: fixture.clock.now())
        #expect(completion.outcome() == .complete)
        let whole = RequestDiagnostic(
            configID: GateFixture.configID, session: SessionKey(host: token.host, session: token.session),
            purpose: .playback, characters: 40, completion: completion, settlement: try #require(settled),
            audio: ReceivedAudioDiagnostic(transferEnd: .clean, check: .valid, frames: 350, audioSeconds: 8.4, strayBytes: 0))
        #expect(whole.outcome == .complete)
        #expect(whole.bodyFraming == .connectionClose)
        #expect(!whole.wasResent)
        #expect(!whole.reusedConnection)
        #expect(whole.urlErrorCode == nil)
        #expect(whole.lostCounted == 0)
        let event = DiagnosticEvent.request(whole)
        #expect(stringFields(in: event) == [])
        #expect(try JSONDecoder().decode(DiagnosticEvent.self, from: JSONEncoder().encode(event)) == event)
        // Stored by name: a new protocol is a new case, never a renamed one.
        #expect(NetworkProtocol.allCases.map(\.rawValue) == ["http1", "h2", "h3", "other"])
    }

    /// "No key stored", "Keychain locked", "Wi-Fi-only on cellular" and "a portal answered"
    /// are different lines of the log, not four identical never-sent ones.
    @Test func requestEventSaysWhyNothingWasSent() throws {
        func event(_ completion: SynthesisCompletion) throws -> RequestDiagnostic {
            let fixture = GateFixture()
            let token = try #require(fixture.textToken())
            let settled = fixture.gate.finishText(
                token, result: TextResult(outcome: completion.outcome()), now: fixture.clock.now())
            return RequestDiagnostic(
                configID: GateFixture.configID, session: SessionKey(host: token.host, session: token.session),
                purpose: .buffering, characters: 40, completion: completion, settlement: try #require(settled))
        }
        let nothingStarted = AttemptReport(requestStarted: false, bodyFullySent: false)
        let locked = try event(SynthesisCompletion(report: nothingStarted, localFailure: .secretStoreUnavailable, timing: Self.timing))
        #expect(locked.outcome == .neverSentCanceled)
        #expect(locked.localFailure == .secretStoreUnavailable)
        #expect(locked.unavailableReason == nil)
        let wifiOnly = try event(SynthesisCompletion(
            report: AttemptReport(urlErrorCode: -1009, requestStarted: false, bodyFullySent: false),
            unavailableReason: .requestForbidsCellular, timing: Self.timing))
        #expect(wifiOnly.outcome == .neverSentCanceled)
        #expect(wifiOnly.localFailure == nil)
        #expect(wifiOnly.unavailableReason == .requestForbidsCellular)
        #expect(wifiOnly.urlErrorCode == -1009)
        let portal = try event(SynthesisCompletion(
            report: AttemptReport(requestStarted: true, bodyFullySent: true, httpStatus: 200),
            responseIsNotAudio: true, timing: Self.timing))
        #expect(portal.outcome == .neverSentTLS)
        #expect(portal.responseIsNotAudio)
        #expect(portal.status == 200)
        #expect(!locked.responseIsNotAudio)
        for diagnostic in [locked, wifiOnly, portal] {
            let event = DiagnosticEvent.request(diagnostic)
            #expect(stringFields(in: event) == [])
            #expect(try JSONDecoder().decode(DiagnosticEvent.self, from: JSONEncoder().encode(event)) == event)
        }
        #expect(LocalRequestFailure.allCases.map(\.rawValue)
            == ["configUnusable", "secretStoreUnavailable", "nothingToSay", "sessionRetired", "spendGuard"])
    }

    /// Decision 81: every 2xx audio answer's line says what arrived and the fact that
    /// decided its fate: how the transfer ended, the frames, their length in whole
    /// milliseconds, the format check, the stray bytes. Entries written before it (with a
    /// closing-silence `audioCut`, an `endOfBodyUnverified` flag, a `cutAudio` or
    /// `silentAudio` outcome) still read.
    @Test func aReceivedAnswerSaysWhatArrived() throws {
        let audio = ReceivedAudioDiagnostic(transferEnd: .clean, check: .valid, frames: 281, audioSeconds: 6.7444, strayBytes: 0)
        #expect(audio.audioMilliseconds == 6_744 && audio.frames == 281 && audio.strayBytes == 0)
        #expect(ReceivedAudioDiagnostic(transferEnd: .clean, check: .valid, frames: 0, audioSeconds: .nan, strayBytes: 0)
            .audioMilliseconds == 0)
        let event = try Self.requestEvent()
        #expect(event.audio == ReceivedAudioDiagnostic(
            transferEnd: .broken, check: .strayBytes, frames: 25, audioSeconds: 0.6, strayBytes: 112))
        let json = String(decoding: try JSONEncoder().encode(DiagnosticEvent.request(event)), as: UTF8.self)
        #expect(json.contains("\"audioMilliseconds\":600"))
        #expect(json.contains("\"transferEnd\":\"broken\""))
        #expect(json.contains("\"bodyFraming\":\"chunked\""))
        // Stored by name.
        #expect(ReceivedAudioCheck.allCases.map(\.rawValue) == ["valid", "noFrames", "undecodable", "strayBytes"])
        #expect(BodyFraming.allCases.map(\.rawValue) == ["streamFrames", "contentLength", "chunked", "connectionClose"])
        #expect(ReceivedAudioDiagnostic.TransferEnd.allCases.map(\.rawValue) == ["clean", "broken"])
        // An entry of build 14: its fields of decision 80 are passed over, its outcome reads.
        var older = try JSONSerialization.jsonObject(with: JSONEncoder().encode(event)) as? [String: Any] ?? [:]
        older["audio"] = nil
        older["bodyFraming"] = nil
        older["outcome"] = "cutAudio"
        older["endOfBodyUnverified"] = false
        older["audioCut"] = ["audioMilliseconds": 6_744, "closingSilenceMilliseconds": 284, "neededSilenceMilliseconds": 320,
                             "endUndecodable": false]
        let decoded = try JSONDecoder().decode(RequestDiagnostic.self, from: JSONSerialization.data(withJSONObject: older))
        #expect(decoded.audio == nil && decoded.bodyFraming == nil && decoded.outcome == .cutAudio)
        older["outcome"] = "silentAudio"
        let silent = try JSONDecoder().decode(RequestDiagnostic.self, from: JSONSerialization.data(withJSONObject: older))
        #expect(silent.outcome == .silentAudio)
    }

    @Test func everyAttemptOutcomeHasAName() {
        typealias Outcome = RequestDiagnostic.Outcome
        var seen: Set<Outcome> = []
        for cause in NeverSentCause.allCases { seen.insert(Outcome(.neverSent(cause))) }
        #expect(seen.count == NeverSentCause.allCases.count)
        #expect(Outcome(.neverSent(.noPath)) == .neverSentNoPath)
        #expect(Outcome(.neverSent(.tls)) == .neverSentTLS)
        let others: [(AttemptOutcome, Outcome)] = [
            (.notFullySent, .notFullySent), (.httpStatus(429), .httpStatus), (.possiblySent, .possiblySent),
            (.startedThenDropped, .startedThenDropped), (.invalidAudio, .invalidAudio), (.complete, .complete),
        ]
        for (outcome, name) in others {
            #expect(Outcome(outcome) == name)
            seen.insert(name)
        }
        // Every name but the two that only entries of earlier builds carry.
        #expect(seen == Set(Outcome.allCases).subtracting([.cutAudio, .silentAudio]))
        #expect(TextPurpose.allCases.map { RequestDiagnostic.Purpose($0).rawValue } == ["playback", "interactive", "buffering"])
    }

    @Test func checkEventCarriesResultVerdictAndRoundTrip() {
        let request = ProbeRequest(session: SessionKey(host: GateFixture.host, generation: 4))
        let passed = CheckDiagnostic(request: request, isForced: false, result: .answered(status: 401, roundTripSeconds: 0.085))
        #expect(passed.result == .answered)
        #expect(passed.verdict == .passed)
        #expect(passed.status == 401)
        #expect(passed.roundTripSeconds == 0.085)
        #expect(passed.sessionGeneration == 4)
        #expect(passed.urlErrorCode == nil)
        let busy = CheckDiagnostic(request: request, isForced: false, result: .answered(status: 503, roundTripSeconds: 0.2))
        #expect(busy.verdict == .serverTrouble)
        let limited = CheckDiagnostic(request: request, isForced: false, result: .answered(status: 429, roundTripSeconds: 0.2))
        #expect(limited.verdict == .failed)
        let offline = CheckDiagnostic(
            request: request, isForced: true, result: .failed(urlErrorCode: -1009, unavailableReason: .wifiDenied))
        #expect(offline.result == .noPath)
        #expect(offline.verdict == .failed)
        #expect(offline.status == nil)
        #expect(offline.roundTripSeconds == nil)
        #expect(offline.urlErrorCode == -1009)
        #expect(offline.unavailableReason == .wifiDenied)
        #expect(offline.isForced)
        let portal = CheckDiagnostic(request: request, isForced: false, result: .failed(urlErrorCode: -1202))
        #expect(portal.result == .certificateFailure)
        let refused = CheckDiagnostic(request: request, isForced: false, result: .failed(urlErrorCode: -1022))
        #expect(refused.result == .refusedByPolicy)
        let silent = CheckDiagnostic(request: request, isForced: false, result: .failed(urlErrorCode: -1001))
        #expect(silent.result == .noAnswer)
    }

    @Test func everyCloudStateHasAName() {
        typealias State = CloudStateDiagnostic.State
        let states: [(CloudState, State)] = [
            (.healthy, .healthy), (.offline, .offline), (.degraded, .degraded), (.recovering, .recovering),
            (.serverTrouble, .serverTrouble), (.rateLimited(until: 5, consecutive: 3), .rateLimited),
            (.quotaSuspected, .quotaSuspected), (.quotaExhausted, .quotaExhausted),
            (.authFailed, .authFailed), (.configError, .configError),
        ]
        for (state, name) in states { #expect(State(state) == name) }
        #expect(Set(states.map(\.1)) == Set(State.allCases))
        let change = CloudStateDiagnostic(configID: "primary", from: .healthy, to: .rateLimited(until: 90, consecutive: 3))
        #expect(change.config == .hashed("primary"))
        #expect(change.from == .healthy)
        #expect(change.to == .rateLimited)
        #expect(change.consecutiveRejections == 3)
        #expect(CloudStateDiagnostic(configID: "primary", from: .degraded, to: .recovering).consecutiveRejections == nil)
    }

    @Test func pathEventSaysWhatKindOfNetworkAndNotWhichOne() throws {
        let wifi = NetworkIdentity(primary: NetworkInterface(kind: .wifi, name: "en0"), networkToken: "192.168.1.1")
        let available = PathDiagnostic(NetworkPathReport(path: .available(wifi), isConstrained: true))
        #expect(available.status == .available)
        #expect(available.interface == .wifi)
        #expect(!available.vpnActive)
        #expect(available.isConstrained)
        #expect(!available.isExpensive)
        let none = PathDiagnostic(NetworkPathReport(path: .none, unavailableReason: .cellularDenied))
        #expect(none.status == .none)
        #expect(none.interface == nil)
        #expect(none.unavailableReason == .cellularDenied)
        #expect(PathDiagnostic(NetworkPathReport(path: .unknown)).status == .unknown)
        #expect(NetworkInterfaceKind.allCases.map { PathDiagnostic.Interface($0).rawValue } == ["wifi", "cellular", "wired", "other"])
        // A satellite path is no path, and the line says why (design-3 §6.3).
        let satellite = PathDiagnostic(NetworkPathReport(path: .none, isUltraConstrained: true))
        #expect(satellite.status == .none)
        #expect(satellite.isUltraConstrained == true)
        #expect(none.isUltraConstrained == nil)
        // Written before the flag existed: still read.
        let older = #"{"status":"none","vpnActive":false,"isConstrained":false,"isExpensive":false}"#
        let decoded = try JSONDecoder().decode(PathDiagnostic.self, from: Data(older.utf8))
        #expect(decoded.isUltraConstrained == nil)
        #expect(decoded.status == .none)
    }

    // MARK: App Intents (requests-9)

    /// An intent line names the intent and option by fixed names, as the export shows them:
    /// a renamed case would make two builds' logs disagree.
    @Test func intentLinesAreFixedNamesAndNumbers() throws {
        let event = DiagnosticEvent.intent(IntentDiagnostic(.navigate, option: .lastParagraph, outcome: .done, milliseconds: 38))
        #expect(event.kind == .intent)
        #expect(stringFields(in: event) == [])
        let json = String(decoding: try JSONEncoder().encode(event), as: UTF8.self)
        #expect(json.contains(#""navigate""#))
        #expect(json.contains(#""lastParagraph""#))
        #expect(try JSONDecoder().decode(DiagnosticEvent.self, from: Data(json.utf8)) == event)
        #expect(IntentDiagnostic(.seek, outcome: .overdue, milliseconds: -3).milliseconds == 0)
        #expect(IntentDiagnostic.Intent.allCases.count == 19)
        #expect(IntentDiagnostic.Outcome.allCases.map(\.rawValue) == ["done", "failed", "overdue"])
        #expect(IntentDiagnostic.Option.allCases.count == 11 + 9 + 4 + 5)
    }

    // MARK: Fonts (decision 79)

    /// A font line names the family by its catalog code and everything else by fixed names.
    @Test func fontLinesAreCodesAndFixedNames() throws {
        let event = DiagnosticEvent.font(FontDiagnostic(
            .matchEnded, family: 3, trigger: .launchRemembered, network: .other, outcome: .neededDownload,
            milliseconds: 118))
        #expect(event.kind == .font)
        #expect(stringFields(in: event) == [])
        let json = String(decoding: try JSONEncoder().encode(event), as: UTF8.self)
        #expect(json.contains(#""launchRemembered""#))
        #expect(json.contains(#""neededDownload""#))
        #expect(json.contains(#""family":3"#))
        #expect(try JSONDecoder().decode(DiagnosticEvent.self, from: Data(json.utf8)) == event)
        #expect(FontDiagnostic(.matchEnded, family: 0, trigger: .tap, network: .offline, milliseconds: -4).milliseconds == 0)
        #expect(FontDiagnostic(.matchStarted, family: 0, trigger: .tap, network: .offline).milliseconds == nil)
        #expect(FontDiagnostic.Trigger.allCases.map(\.rawValue) == ["launchReaderFont", "launchRemembered", "tap", "launchProbe"])
        #expect(FontDiagnostic.Event.allCases.map(\.rawValue) == ["matchStarted", "matchEnded", "probeEnded"])
        // The launch's catalog probe: one line with counts.
        let probe = DiagnosticEvent.font(FontDiagnostic(
            .probeEnded, family: 0, trigger: .launchProbe, network: .offline, milliseconds: 2_900, probed: 20, found: 2))
        #expect(stringFields(in: probe) == [])
        let probeJSON = String(decoding: try JSONEncoder().encode(probe), as: UTF8.self)
        #expect(probeJSON.contains(#""probed":20"#) && probeJSON.contains(#""found":2"#))
        #expect(try JSONDecoder().decode(DiagnosticEvent.self, from: Data(probeJSON.utf8)) == probe)
        #expect(FontDiagnostic(.probeEnded, family: 0, trigger: .launchProbe, network: .other, probed: -1, found: -2).probed == 0)
        #expect(
            FontDiagnostic.Outcome.allCases.map(\.rawValue) == ["onDevice", "downloaded", "neededDownload", "failed", "canceled"])
    }

    // MARK: Startup trace (design-2 §2.4)

    @Test func startupStagesAreNumbersAndEnumsOnly() throws {
        let stage = StartupDiagnostic(trace: 7, kind: .start, stage: .requestSent, milliseconds: 412, characters: 100)
        let event = DiagnosticEvent.startup(stage)
        #expect(event.kind == .startup)
        #expect(stringFields(in: event) == [])
        #expect(try JSONDecoder().decode(DiagnosticEvent.self, from: JSONEncoder().encode(event)) == event)
        #expect(stage.waitedFor == [])
        #expect(StartupDiagnostic.Stage.allCases.first == .commandReceived)
        #expect(StartupDiagnostic.Stage.allCases.count == 20)
    }

    @Test func secondsBecomeWholeMilliseconds() {
        func ms(_ seconds: Double) -> Int {
            StartupDiagnostic(trace: 1, kind: .seek, stage: .audioStarted, seconds: seconds).milliseconds
        }
        #expect(ms(0.4125) == 413)
        #expect(ms(1) == 1_000)
        #expect(ms(-0.2) == 0)
        #expect(ms(.nan) == 0)
        #expect(ms(.infinity) == 0)
        #expect(ms(1e300) > 0)
    }

    @Test func whatClosesATrace() {
        #expect(StartupDiagnostic.closingStage(of: .start) == .audioStarted)
        #expect(StartupDiagnostic.closingStage(of: .seek) == .audioStarted)
        #expect(StartupDiagnostic.closingStage(of: .retune) == .retuneCut)
        #expect(StartupDiagnostic(trace: 1, kind: .start, stage: .audioStarted, milliseconds: 900).closesTrace)
        #expect(!StartupDiagnostic(trace: 1, kind: .retune, stage: .audioStarted, milliseconds: 900).closesTrace)
        #expect(StartupDiagnostic(trace: 1, kind: .retune, stage: .retuneCut, milliseconds: 900).closesTrace)
        #expect(StartupDiagnostic(trace: 1, kind: .seek, stage: .gaveUp, milliseconds: 30_000).closesTrace)
    }

    @Test func everyHoldReasonHasAName() {
        let reasons: [(HoldReason, StartupDiagnostic.WaitReason)] = [
            (.notRegistered, .notRegistered), (.notNeeded, .notNeeded), (.offline, .offline),
            (.waitingForCheck, .waitingForCheck), (.checkInFlight, .checkInFlight), (.textInFlight, .textInFlight),
            (.lossBackoff, .lossBackoff), (.serverBackoff, .serverBackoff), (.governor, .governor),
            (.downloadsPaused, .downloadsPaused), (.cooldown, .cooldown), (.quotaSchedule, .quotaSchedule),
            (.waitingForUser, .waitingForUser),
        ]
        for (reason, name) in reasons { #expect(StartupDiagnostic.WaitReason(reason) == name) }
        #expect(Set(reasons.map(\.1)).count == StartupDiagnostic.WaitReason.allCases.count)
    }

    @Test func rendererEventsHaveNames() {
        let item = RenderItemID()
        let names: [(RendererEvent, PlaybackDiagnostic.Event)] = [
            (.started(item), .itemStarted), (.stalled(item), .stalled), (.recovered(item), .recovered),
            (.finished(item), .itemFinished), (.failed(item), .itemFailed),
            (.engineReset(lastPosition: RenderPosition(item: item, sample: 48_000)), .engineReset),
            (.engineReset(lastPosition: nil), .engineReset),
        ]
        for (event, name) in names { #expect(PlaybackDiagnostic.Event(event) == name) }
    }

    /// Builds up to 14 noted `pieceSalvaged` when they stored the kept part of a response
    /// they took for cut; nothing writes it since decision 81, and those lines still read.
    @Test func aStorageLineOfAnEarlierBuildThatSalvagedStillReads() throws {
        let line = Data(#"{"storage":{"_0":{"event":"pieceSalvaged","count":1,"bytes":26352}}}"#.utf8)
        let decoded = try JSONDecoder().decode(DiagnosticEvent.self, from: line)
        #expect(decoded == .storage(StorageDiagnostic(.pieceSalvaged, bytes: 26_352)))
        let written = DiagnosticEvent.storage(StorageDiagnostic(.pieceSalvaged, bytes: 26_352))
        #expect(try JSONDecoder().decode(DiagnosticEvent.self, from: JSONEncoder().encode(written)) == written)
    }

    @Test func inMemorySinkKeepsEventsInOrder() {
        let sink = InMemoryDiagnostics()
        let log: any DiagnosticsSink = sink
        log.record(.lifecycle(LifecycleDiagnostic(.launched)))
        log.record(.playback(PlaybackDiagnostic(.stalled, value: 0.4)))
        log.record(.storage(StorageDiagnostic(.evicted, count: 3, bytes: 123_456)))
        #expect(sink.events.map(\.kind) == [.lifecycle, .playback, .storage])
        #expect(sink.events.last == .storage(StorageDiagnostic(.evicted, count: 3, bytes: 123_456)))
    }
}
