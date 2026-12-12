import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSConfig
import TTSControl
@testable import AzureTTS

/// The one test that talks to the real service (PLAN 12 "live Azure smoke tests"). It runs
/// only with `NOVELHERE_LIVE_AZURE=1` in the environment, spends one keyless check and one
/// piece of at most 120 characters, and prints sizes and timings only.
///
/// The config, with its key, is read at run time from the gitignored fixture
/// `TestFixtures/azure-tts.local.json` with the DEBUG fixture loader (`LocalAzureFixture`,
/// decision 87); nothing of it is printed.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NOVELHERE_LIVE_AZURE"] == "1"), .timeLimit(.minutes(1)))
struct LiveAzureTests {
    /// The opening of Lu Xun's "My Old Home" (1921, public domain), as in
    /// `Spikes/azure-measure/passages.txt`.
    static let passage = "我冒了严寒，回到相隔二千余里，别了二十余年的故乡去。时候既然是深冬；渐近故乡时，天气又阴晦了，冷风吹进船舱中，呜呜的响，从篷隙向外一望，苍黄的天底下，远近横着几个萧索的荒村，没有一些活气。"

    static var fixture: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("TestFixtures/azure-tts.local.json")
    }

    @Test func oneCheckAndOnePieceFromTheRealService() async throws {
        #expect(Self.passage.count <= 120)
        let voice = try #require(LocalAzureFixture.voices(in: Data(contentsOf: Self.fixture)).first)
        let config = voice.config
        let reference = SecretReference(configID: "live-azure")
        let secrets = InMemorySecretStore()
        secrets.store(ConfigSecrets(primary: voice.key), for: reference)

        let metrics = Collected<URLSessionTaskMetrics>()
        let client = AzureSpeechClient(
            secrets: secrets, clock: SystemTimeSource(), endpoint: nil, metricsObserver: { metrics.append($0) })
        var gate = GateFixture(host: HostKey(config.host))
        let token = try gate.textToken()

        let check = await client.probe(ProbeRequest(session: SessionKey(host: token.host, session: token.session)))
        guard case .answered(let checkStatus, let roundTrip) = check.check else {
            Issue.record("the check was not answered: error \(check.urlErrorCode ?? 0)")
            return
        }
        #expect(checkStatus == 401)
        guard case .passed = ReachabilityCheck.verdict(for: check.check) else {
            Issue.record("the check did not pass: status \(checkStatus)")
            return
        }

        let queue = SynthesisEventQueue()
        client.synthesize(SynthesisRequest(token: token, text: Self.passage, config: config, secret: reference), to: queue)
        let transcript = try await Transcript(draining: queue)
        let completion = try transcript.completion()

        let head = try #require(transcript.heads.first)
        #expect(head.status == 200)
        #expect(head.isAudio)
        #expect(transcript.chunkCount > 1)
        // An MPEG audio frame header, or an ID3 tag in front of one.
        let bytes = transcript.bytes
        #expect(bytes.starts(with: [0xFF]) || bytes.starts(with: Data("ID3".utf8)))
        #expect(completion.report == AttemptReport(
            requestStarted: true, bodyFullySent: true, httpStatus: 200, bytesReceived: bytes.count))
        #expect(completion.outcome() == .complete)
        #expect(completion.localFailure == nil)

        let textTransaction = try #require(metrics.values.last?.transactionMetrics.last)
        #expect(textTransaction.isReusedConnection)
        let format = MP3StreamFormat(azureOutputFormat: config.outputFormat)
        print(
            "LIVE check: status \(checkStatus), round trip \(Int(roundTrip * 1_000)) ms;",
            "text: \(Self.passage.count) characters, status \(head.status), \(bytes.count) bytes in \(transcript.chunkCount) chunks,",
            "first byte \(Int((completion.timing.firstByteSeconds ?? -1) * 1_000)) ms, total \(Int(completion.timing.totalSeconds * 1_000)) ms,",
            "audio \(format.map { String(format: "%.2f", $0.duration(ofBytes: bytes.count)) } ?? "?") s,",
            "protocol \(textTransaction.networkProtocolName ?? "?"), reused connection \(textTransaction.isReusedConnection),",
            "transactions \(metrics.values.map(\.transactionMetrics.count))")
    }
}
