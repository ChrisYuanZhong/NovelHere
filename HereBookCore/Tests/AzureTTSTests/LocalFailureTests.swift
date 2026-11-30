import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSConfig
import TTSControl
@testable import AzureTTS

/// Requests that end before URLSession is asked for anything: nothing reaches the server,
/// and the one event says why.
@Suite(.timeLimit(.minutes(1)))
struct LocalFailureTests {
    struct LockedStore: SecretStore {
        func secrets(for reference: SecretReference) throws(SecretStoreError) -> ConfigSecrets? {
            throw .unavailable(code: -25308)
        }

        func store(_ secrets: ConfigSecrets, for reference: SecretReference) throws(SecretStoreError) {}
        func remove(_ reference: SecretReference) throws(SecretStoreError) {}
        func references() throws(SecretStoreError) -> [SecretReference] { [] }
    }

    /// Sends one request that must fail locally and returns its completion.
    static func failure(
        secrets: any SecretStore = Fake.secrets(), host: HostKey = Fake.host, config: AzureVoiceConfig = Fake.config,
        text: String = Fake.text, budget: (any RequestBudget)? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> SynthesisCompletion {
        let server = try await LoopbackServer.start { connection, _ in connection.close() }
        var fixture = GateFixture(host: host)
        let token = try fixture.textToken()
        let client = AzureSpeechClient(
            secrets: secrets, clock: SystemTimeSource(),
            endpoint: EndpointOverride(scheme: "http", host: "127.0.0.1", port: server.port), metricsObserver: nil,
            budget: budget)
        let queue = SynthesisEventQueue()
        client.synthesize(
            SynthesisRequest(token: token, text: text, config: config, secret: SecretReference(configID: Fake.configID)),
            to: queue)
        let transcript = try await Transcript(draining: queue)
        let completion = try transcript.completion(sourceLocation: sourceLocation)

        #expect(transcript.events.count == 1, sourceLocation: sourceLocation)
        #expect(completion.report == AttemptReport(requestStarted: false, bodyFullySent: false), sourceLocation: sourceLocation)
        #expect(AttemptClassifier.cost(of: completion.outcome()).refundsLimiterSlot, sourceLocation: sourceLocation)
        #expect(server.connectionCount == 0, sourceLocation: sourceLocation)
        return completion
    }

    @Test func noStoredKeyIsAnUnusableConfig() async throws {
        let completion = try await Self.failure(secrets: InMemorySecretStore())
        #expect(completion.localFailure == .configUnusable)
        #expect(completion.outcome() == .neverSent(.policy))
    }

    @Test(arguments: ["   ", "abc\u{7}def"])
    func aKeyThatCannotBeAHeaderIsAnUnusableConfig(key: String) async throws {
        let completion = try await Self.failure(secrets: Fake.secrets(key: key))
        #expect(completion.localFailure == .configUnusable)
    }

    @Test func aConfigForAnotherHostThanTheTokensIsUnusable() async throws {
        let completion = try await Self.failure(config: AzureVoiceConfig(region: "eastus", voice: "zh-CN-XiaoxiaoNeural"))
        #expect(completion.localFailure == .configUnusable)
    }

    /// The key is never sent to a host that is not a speech host of the service.
    @Test func aHostThatIsNotAzuresIsUnusable() async throws {
        let config = AzureVoiceConfig(host: "tts.example.com", region: "westus", voice: "zh-CN-XiaoxiaoNeural")
        let completion = try await Self.failure(host: HostKey(config.host), config: config)
        #expect(completion.localFailure == .configUnusable)
        #expect(completion.outcome() == .neverSent(.policy))
    }

    @Test func aSecretStoreThatCannotBeReadIsReportedAsSuch() async throws {
        let completion = try await Self.failure(secrets: LockedStore())
        #expect(completion.localFailure == .secretStoreUnavailable)
        #expect(completion.outcome() == .neverSent(.canceled))
    }

    @Test func textWithNothingToSayIsNotSent() async throws {
        let completion = try await Self.failure(text: "……！？")
        #expect(completion.localFailure == .nothingToSay)
        #expect(completion.outcome() == .neverSent(.canceled))
    }

    #if DEBUG
    /// The DEBUG spend guard's refusal (design-2 §2.5): never built, settled as an unusable
    /// config, so the scheduler asks nothing again until an edit or a retry tap.
    @Test func aRequestTheSpendGuardRefusesIsNotSent() async throws {
        let spendGuard = AzureSpendGuard(store: MemorySpendGuardStore(.init(requests: 0, characters: 5_000)))
        let completion = try await Self.failure(budget: spendGuard)
        #expect(completion.localFailure == .spendGuard)
        #expect(completion.outcome() == .neverSent(.policy))
        #expect(spendGuard.refusals == 1)
    }
    #endif
}
