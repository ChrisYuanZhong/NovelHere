import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSConfig
import TTSControl
@testable import AzureTTS

/// The key is in the outgoing header and nowhere else; the text is in the outgoing body and
/// nowhere else. Every string this module can turn into is searched for both.
@Suite(.timeLimit(.minutes(1)))
struct KeySecrecyTests {
    /// Every text a value can become: printed, debug-printed and dumped with all it holds.
    static func texts(of value: Any) -> [String] {
        var dumped = ""
        dump(value, to: &dumped)
        return [String(describing: value), String(reflecting: value), dumped]
    }

    static func json(_ value: some Encodable) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    @Test func noStringOfThisModuleContainsTheKeyOrTheText() async throws {
        let hold = Signal()
        let held = Signal()
        // A server that repeats what it was sent wherever an answer has room for it.
        let server = try await LoopbackServer.start { connection, _ in
            while let request = await connection.readRequest() {
                let key = request.headers["ocp-apim-subscription-key"] ?? "none"
                let echo = #"{"error":"key \#(key) is over its quota for: \#(String(decoding: request.body, as: UTF8.self))"}"#
                switch request.method == "GET" ? "check" : request.headers["user-agent"] {
                case "check":
                    await connection.send(responseHead(401, ["Content-Length: 0"]))
                case "rejected":
                    await connection.send(responseHead(429, [
                        "Retry-After: 30", "X-Echo: \(key)", "Content-Type: text/plain; note=\(key)",
                        "Content-Length: \(echo.utf8.count)",
                    ]) + echo)
                case "held":
                    await connection.send(responseHead(200, ["Content-Type: audio/mpeg", "Transfer-Encoding: chunked"]))
                    await connection.sendChunk(Fake.audio(720))
                    held.open()
                    await hold.hold()
                    return connection.close()
                default:
                    await connection.send(responseHead(200, ["Content-Type: audio/mpeg", "Content-Length: 720"]))
                    await connection.send(Fake.audio(720))
                }
            }
        }
        defer { hold.open() }
        var gate = GateFixture()
        let token = try gate.textToken()
        let session = SessionKey(host: token.host, session: token.session)
        let client = AzureSpeechClient(
            secrets: Fake.secrets(), clock: SystemTimeSource(),
            endpoint: EndpointOverride(scheme: "http", host: "127.0.0.1", port: server.port), metricsObserver: nil)
        func request(step: String) -> SynthesisRequest {
            var config = Fake.config
            // The step travels in the one header a config can set: User-Agent.
            config.userAgent = step
            return SynthesisRequest(token: token, text: Fake.text, config: config, secret: SecretReference(configID: Fake.configID))
        }
        func run(_ request: SynthesisRequest, on client: AzureSpeechClient) async throws -> [SynthesisEvent] {
            let queue = SynthesisEventQueue()
            client.synthesize(request, to: queue)
            return try await Transcript(draining: queue).events
        }
        var produced: [String] = []

        // A check, a complete answer, a rejection that repeats the key, a cancelled answer.
        let checkRequest = ProbeRequest(session: session)
        let check = await client.probe(checkRequest)
        produced += Self.texts(of: check)
        produced.append(try Self.json(DiagnosticEvent.check(CheckDiagnostic(request: checkRequest, isForced: false, result: check))))

        let complete = request(step: "audio")
        produced += Self.texts(of: complete)
        produced += try await run(complete, on: client).flatMap(Self.texts)

        let rejected = try await run(request(step: "rejected"), on: client)
        produced += rejected.flatMap(Self.texts)
        guard case .finished(let rejection) = rejected.last else {
            Issue.record("no terminal event")
            return
        }
        #expect(rejection.outcome() == .httpStatus(429))
        #expect(rejection.hints == ServerHints(retryAfter: 30, bodyMentionsQuota: true))
        let settled = gate.gate.finishText(
            token, result: TextResult(outcome: rejection.outcome(), hints: rejection.hints), now: gate.clock.now())
        let settlement = try #require(settled)
        produced.append(try Self.json(DiagnosticEvent.request(RequestDiagnostic(
            configID: Fake.configID, session: session, purpose: .playback, characters: Fake.text.count,
            completion: rejection, settlement: settlement))))

        let heldRequest = request(step: "held")
        let heldQueue = SynthesisEventQueue()
        client.synthesize(heldRequest, to: heldQueue)
        await held.wait()
        produced += Self.texts(of: client)
        client.cancel(heldRequest.id)
        produced += try await Transcript(draining: heldQueue).events.flatMap(Self.texts)

        // Endings without an answer: a refused connection, a failure before sending.
        let nowhere = AzureSpeechClient(
            secrets: Fake.secrets(), clock: SystemTimeSource(),
            endpoint: EndpointOverride(scheme: "http", host: "127.0.0.1", port: try await LoopbackServer.closedPort()),
            metricsObserver: nil)
        produced += try await run(request(step: "audio"), on: nowhere).flatMap(Self.texts)
        produced += Self.texts(of: await nowhere.probe(checkRequest))
        let keyless = AzureSpeechClient(secrets: InMemorySecretStore(), clock: SystemTimeSource())
        produced += try await run(request(step: "audio"), on: keyless).flatMap(Self.texts)
        produced += Self.texts(of: keyless)

        // The key and the text did travel: this test would otherwise prove nothing.
        let posts = server.requests.filter { $0.method == "POST" }
        #expect(posts.count == 3)
        #expect(posts.allSatisfy { $0.headers["ocp-apim-subscription-key"] == Fake.key })
        #expect(posts.allSatisfy { String(decoding: $0.body, as: UTF8.self).contains(Fake.text) })
        #expect(server.requests.filter { $0.method == "GET" }.allSatisfy { $0.headers["ocp-apim-subscription-key"] == nil })

        #expect(produced.count > 40)
        for text in produced {
            #expect(!text.contains(Fake.key))
            #expect(!text.contains(Fake.key.prefix(12)))
            #expect(!text.contains(Fake.key.suffix(12)))
            #expect(!text.contains(Fake.text))
            #expect(!text.contains(Fake.text.prefix(6)))
        }
    }
}
