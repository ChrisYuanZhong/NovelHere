import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSConfig
import TTSControl
@testable import AzureTTS

/// The calls of the setup and the voice editor (design-2 §7.4), on the loopback server:
/// nothing here reaches Azure.
@Suite(.timeLimit(.minutes(1)))
struct AzureOneOffClientTests {
    static let secret = SecretReference(configID: Fake.configID)
    static let voicesJSON = """
        [{"ShortName":"zh-CN-XiaoxiaoMultilingualNeural","DisplayName":"Xiaoxiao Multilingual","LocalName":"晓晓 多语言",
          "Gender":"Female","Locale":"zh-CN","SampleRateHertz":"24000","VoiceType":"Neural","Status":"GA",
          "SecondaryLocaleList":["en-US"],"VoiceTag":{"ModelSeries":["Multilingual"]}},
         {"ShortName":"zh-CN-Bo:MAI-Voice-2","Locale":"zh-CN","VoiceType":"NeuralHD","Status":"Preview"}]
        """

    enum Call: CaseIterable {
        case voiceList, sample, regionCheck
    }

    /// A client pointed at a server that answers every request with `status`, `body` and
    /// `headers`.
    static func answering(
        _ status: Int, body: Data = Data(), headers: [String] = []
    ) async throws -> (AzureOneOffClient, LoopbackServer) {
        let server = try await LoopbackServer.start { connection, _ in
            guard await connection.readRequest() != nil else { return }
            await connection.send(responseHead(status, headers + ["Content-Length: \(body.count)", "Connection: close"]))
            await connection.send(body)
            connection.close()
        }
        return (client(port: server.port), server)
    }

    static func client(
        port: Int, secrets: any SecretStore = Fake.secrets(), budget: (any RequestBudget)? = nil,
        timeoutSeconds: TimeInterval = AzureOneOffClient.timeoutSeconds
    ) -> AzureOneOffClient {
        AzureOneOffClient(
            secrets: secrets, endpoint: EndpointOverride(scheme: "http", host: "127.0.0.1", port: port), budget: budget,
            timeoutSeconds: timeoutSeconds)
    }

    static func run(_ call: Call, on client: AzureOneOffClient) async -> OneOffResponse {
        switch call {
        case .voiceList: await client.voiceList(host: Fake.config.host, secret: secret).response
        case .sample: await client.sample(text: "你好，我会用这个声音为你朗读。", config: Fake.config, secret: secret)
        case .regionCheck: await client.regionCheck(host: "eastus.tts.speech.microsoft.com")
        }
    }

    // MARK: What is sent

    @Test func theVoiceListCarriesTheKeyAndNothingElse() async throws {
        let (client, server) = try await Self.answering(
            200, body: Data(Self.voicesJSON.utf8), headers: ["Content-Type: application/json; charset=utf-8"])
        let list = await client.voiceList(host: Fake.config.host, secret: Self.secret)
        #expect(list.response.isSuccess)
        #expect(list.response.status == 200)
        #expect(list.response.contentType == "application/json")
        #expect(list.voices?.map(\.shortName) == ["zh-CN-XiaoxiaoMultilingualNeural", "zh-CN-Bo:MAI-Voice-2"])
        #expect(list.voices?.first?.isMultilingual == true)
        #expect(list.voices?.last?.isFixedSpeed == true)
        let request = try #require(server.requests.first)
        #expect(request.method == "GET")
        #expect(request.path == "/cognitiveservices/voices/list")
        #expect(request.headers["ocp-apim-subscription-key"] == Fake.key)
        #expect(request.headers["accept-language"] == "en")
        #expect(request.headers["cookie"] == nil)
        #expect(request.body.isEmpty)
    }

    @Test func theSampleIsATextRequestOfTheVoice() async throws {
        let audio = Fake.audio(1_200)
        let (client, server) = try await Self.answering(200, body: audio, headers: ["Content-Type: audio/mpeg"])
        var config = Fake.config
        config.serverRate = "1.50"
        config.speakingLanguage = "zh-CN"
        let response = await client.sample(text: "你好。", config: config, secret: Self.secret)
        #expect(response.isSuccess)
        #expect(response.body == audio)
        let request = try #require(server.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/cognitiveservices/v1")
        #expect(request.headers["ocp-apim-subscription-key"] == Fake.key)
        #expect(request.headers["x-microsoft-outputformat"] == AzureVoiceConfig.defaultOutputFormat)
        let body = String(decoding: request.body, as: UTF8.self)
        #expect(body == SSMLBuilder().ssml(for: "你好。", config: config))
        #expect(body.contains("<lang xml:lang=\"zh-CN\"><prosody rate=\"1.50\">你好。</prosody></lang>"))
    }

    @Test func theRegionCheckCarriesNoKey() async throws {
        let (client, server) = try await Self.answering(401)
        let response = await client.regionCheck(host: "eastus.tts.speech.microsoft.com")
        #expect(response.status == 401)
        #expect(response.outcome == .httpStatus(401))
        let request = try #require(server.requests.first)
        #expect(request.path == "/cognitiveservices/voices/list")
        #expect(request.headers["ocp-apim-subscription-key"] == nil)
    }

    // MARK: Answers

    @Test(arguments: Call.allCases)
    func a401IsAnAnswerWithoutABody(call: Call) async throws {
        let (client, server) = try await Self.answering(401, body: Data("{\"error\":\"denied\"}".utf8))
        let response = await Self.run(call, on: client)
        #expect(response.status == 401)
        #expect(response.outcome == .httpStatus(401))
        #expect(response.body.isEmpty)
        #expect(response.mayHaveBeenSent)
        #expect(!response.isSuccess)
        #expect(server.requests.count == 1)
    }

    @Test(arguments: Call.allCases)
    func a429CarriesItsRetryAfter(call: Call) async throws {
        let (client, server) = try await Self.answering(429, headers: ["Retry-After: 26"])
        let response = await Self.run(call, on: client)
        #expect(response.outcome == .httpStatus(429))
        #expect(response.retryAfterSeconds == 26)
        #expect(server.requests.count == 1)
    }

    /// A 200 that is not a voice list: a portal, or a proxy, answered.
    @Test func aNonJSON200IsNoVoiceList() async throws {
        let (client, server) = try await Self.answering(
            200, body: Data("<html>sign in</html>".utf8), headers: ["Content-Type: text/html"])
        let list = await client.voiceList(host: Fake.config.host, secret: Self.secret)
        #expect(list.response.isSuccess)
        #expect(list.response.contentType == "text/html")
        #expect(list.voices == nil)
        #expect(server.requests.count == 1)
    }

    @Test(arguments: Call.allCases)
    func aTimeoutEndsTheCall(call: Call) async throws {
        let done = Signal()
        let server = try await LoopbackServer.start { connection, _ in
            _ = await connection.readRequest()
            await done.hold()
            connection.close()
        }
        defer { done.open() }
        let client = Self.client(port: server.port, timeoutSeconds: 0.5)
        let response = await Self.run(call, on: client)
        #expect(response.urlErrorCode == URLError.Code.timedOut.rawValue)
        #expect(response.status == nil)
        #expect(response.mayHaveBeenSent)
        #expect(!response.canceledByCaller)
    }

    @Test(arguments: Call.allCases)
    func cancelingTheCallerCancelsTheRequest(call: Call) async throws {
        let received = Signal()
        let done = Signal()
        let server = try await LoopbackServer.start { connection, _ in
            _ = await connection.readRequest()
            received.open()
            await done.hold()
            connection.close()
        }
        defer { done.open() }
        let client = Self.client(port: server.port)
        let task = Task { await Self.run(call, on: client) }
        await received.wait()
        task.cancel()
        let response = await task.value
        #expect(response.canceledByCaller)
        #expect(response.urlErrorCode == URLError.Code.cancelled.rawValue)
        #expect(response.status == nil)
    }

    // MARK: Nothing sent

    @Test func withoutAKeyNothingIsSent() async throws {
        let server = try await LoopbackServer.start { connection, _ in connection.close() }
        let client = Self.client(port: server.port, secrets: InMemorySecretStore())
        for call in [Call.voiceList, .sample] {
            let response = await Self.run(call, on: client)
            #expect(response.localFailure == .configUnusable)
            #expect(response.outcome == .neverSent(.policy))
            #expect(!response.mayHaveBeenSent)
        }
        #expect(server.connectionCount == 0)
    }

    @Test func aHostThatIsNotAzuresGetsNoKey() async throws {
        let server = try await LoopbackServer.start { connection, _ in connection.close() }
        let client = Self.client(port: server.port)
        let list = await client.voiceList(host: "tts.example.com", secret: Self.secret)
        #expect(list.response.localFailure == .configUnusable)
        let check = await client.regionCheck(host: "example.com")
        #expect(check.localFailure == .configUnusable)
        #expect(server.connectionCount == 0)
    }

    #if DEBUG
    @Test func theSpendGuardAdmitsEveryKeyedCall() async throws {
        let (_, server) = try await Self.answering(200, body: Data("[]".utf8))
        let spendGuard = AzureSpendGuard(store: MemorySpendGuardStore(.init(requests: 1, characters: 500)))
        let client = Self.client(port: server.port, budget: spendGuard)
        let list = await client.voiceList(host: Fake.config.host, secret: Self.secret)
        #expect(list.voices == [])
        let refused = await client.sample(text: "你好。", config: Fake.config, secret: Self.secret)
        #expect(refused.localFailure == .spendGuard)
        #expect(!refused.mayHaveBeenSent)
        // Keyless: counted, never refused.
        let check = await client.regionCheck(host: Fake.config.host)
        #expect(check.localFailure == nil)
        #expect(spendGuard.keylessChecks == 1)
        #expect(server.requests.count == 2)
    }
    #endif
}
