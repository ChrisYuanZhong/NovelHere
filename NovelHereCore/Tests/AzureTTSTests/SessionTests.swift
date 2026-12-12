import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSConfig
import TTSControl
@testable import AzureTTS

/// One URLSession per host and generation (PLAN 6.7 rules 2 and 5), and what every session
/// and request is configured with.
@Suite(.timeLimit(.minutes(1)))
struct SessionTests {
    @Test func theCheckAndTheTextAfterItShareOneConnectionAndOnlyTheTextCarriesTheKey() async throws {
        let server = try await LoopbackServer.start { connection, _ in
            while let request = await connection.readRequest() {
                if request.method == "GET" {
                    // A cookie the client must not send back.
                    await connection.send(responseHead(401, ["Set-Cookie: visitor=42; Path=/", "Content-Length: 0"]))
                } else {
                    await connection.send(responseHead(200, ["Content-Type: audio/mpeg", "Content-Length: 4"]) + "abcd")
                }
            }
        }
        let harness = try Harness(port: server.port)
        let check = await harness.client.probe(harness.checkRequest)
        guard case .answered(status: 401, _) = check.check else {
            Issue.record("not answered: \(check)")
            return
        }
        let completion = try await harness.run(harness.request()).completion()
        #expect(completion.outcome() == .complete)

        #expect(server.connectionCount == 1)
        #expect(server.requests.map(\.method) == ["GET", "POST"])
        #expect(harness.metrics.values.last?.transactionMetrics.last?.isReusedConnection == true)
        // What the log is told about it.
        #expect(completion.reusedConnection)
        #expect(completion.networkProtocol == .http1)
        #expect(!completion.wasResent)
        // HTTP/1.1 with a length: URLSession holds the body to it.
        #expect(completion.bodyFraming == .contentLength)
        let post = try #require(server.requests.last)
        #expect(post.path == "/cognitiveservices/v1")
        #expect(post.headers["ocp-apim-subscription-key"] == Fake.key)
        #expect(post.headers["content-type"] == "application/ssml+xml")
        #expect(post.headers["x-microsoft-outputformat"] == "audio-24khz-48kbitrate-mono-mp3")
        #expect(post.headers["user-agent"] == "NovelHere")
        #expect(post.headers["cookie"] == nil)
        // Nothing of the device's own: not its language list either.
        #expect(server.requests.allSatisfy { $0.headers["accept-language"] == "en" })
        #expect(Set(post.headers.keys) == [
            "host", "connection", "content-length", "content-type", "accept", "accept-encoding", "accept-language",
            "user-agent", "ocp-apim-subscription-key", "x-microsoft-outputformat",
        ])
        let body = String(decoding: post.body, as: UTF8.self)
        #expect(body.hasPrefix("<speak"))
        #expect(body.contains(Fake.text))
        #expect(!body.contains(Fake.key))
    }

    /// PLAN 6.7 rule 5 on the connection rule 2 makes the normal one: the text request goes
    /// out on the connection the check opened, the server reads it and hangs up. A client
    /// that sent again would do it here, on a connection it took for stale.
    @Test func aPostOnTheChecksConnectionThatTheServerDropsIsNotSentAgain() async throws {
        let server = try await LoopbackServer.start { connection, _ in
            while let request = await connection.readRequest() {
                guard request.method == "GET" else { return connection.close() }
                await connection.send(responseHead(401, ["Content-Length: 0"]))
            }
        }
        let harness = try Harness(port: server.port)
        let check = await harness.client.probe(harness.checkRequest)
        guard case .answered(status: 401, _) = check.check else {
            Issue.record("not answered: \(check)")
            return
        }
        let completion = try await harness.run(harness.request()).completion()

        #expect(server.requests.map(\.method) == ["GET", "POST"])
        #expect(server.connectionCount == 1)
        #expect(harness.metrics.values.last?.transactionMetrics.last?.isReusedConnection == true)
        #expect(harness.transactions.allSatisfy { $0.count == 1 && !TransportEvidence.wasResent($0) })
        #expect(completion.report == AttemptReport(
            urlErrorCode: URLError.Code.networkConnectionLost.rawValue, requestStarted: true, bodyFullySent: true))
        #expect(completion.outcome() == .possiblySent)
        // The log line this case is known by: -1005 on a reused HTTP/1.1 connection, no answer.
        #expect(completion.reusedConnection)
        #expect(completion.networkProtocol == .http1)
        #expect(!completion.wasResent)
        // No answer arrived: there is no body to have a framing.
        #expect(completion.bodyFraming == nil)
    }

    @Test func aNewGenerationRetiresTheOldSessionWithoutCuttingItsResponse() async throws {
        let audio = Fake.audio(14_400)
        let release = Signal()
        let server = try await LoopbackServer.start { connection, index in
            while let request = await connection.readRequest() {
                guard request.method == "POST" else {
                    await connection.send(responseHead(401, ["Content-Length: 0"]))
                    continue
                }
                await connection.send(responseHead(200, ["Content-Type: audio/mpeg", "Transfer-Encoding: chunked"]))
                await connection.sendChunk(audio.prefix(7_200))
                if index == 0 { await release.hold() }
                await connection.sendChunk(audio.suffix(7_200))
                await connection.sendLastChunk()
            }
        }
        var fixture = GateFixture()
        let oldToken = try fixture.textToken()
        let newToken = try fixture.tokenAfterNetworkChange(finishing: oldToken)
        #expect(newToken.session > oldToken.session)
        let harness = try Harness(port: server.port)
        let oldSession = SessionKey(host: oldToken.host, session: oldToken.session)
        let newSession = SessionKey(host: newToken.host, session: newToken.session)

        // A response is arriving on the old session.
        let running = SynthesisEventQueue()
        harness.client.synthesize(harness.request(token: oldToken), to: running)
        var early: [SynthesisEvent] = []
        while early.count < 2, let event = try await running.next() { early.append(event) }

        // The first use of the new generation: a check, on a connection of its own.
        let check = await harness.client.probe(ProbeRequest(session: newSession))
        guard case .answered(status: 401, _) = check.check else {
            Issue.record("not answered: \(check)")
            return
        }
        #expect(server.connectionCount == 2)

        // The old generation takes nothing new, and nothing is sent for it.
        let requestsBefore = server.requests.count
        let late = try await harness.run(harness.request(token: oldToken))
        let refused = try late.completion()
        #expect(late.events.count == 1)
        #expect(refused.localFailure == .sessionRetired)
        #expect(refused.report == AttemptReport(requestStarted: false, bodyFullySent: false))
        #expect(refused.outcome() == .neverSent(.canceled))
        let lateCheck = await harness.client.probe(ProbeRequest(session: oldSession))
        #expect(lateCheck == .failed(urlErrorCode: URLError.Code.cancelled.rawValue))
        #expect(lateCheck.check == .noAnswer)
        #expect(server.requests.count == requestsBefore)
        #expect(server.connectionCount == 2)

        // The response that was arriving finishes whole.
        release.open()
        let rest = try await Transcript(draining: running)
        let completion = try rest.completion()
        #expect(completion.report.urlErrorCode == nil)
        #expect(completion.report.bytesReceived == audio.count)
        #expect(completion.outcome() == .complete)
        #expect(early.count + rest.events.count >= 4)

        // New text runs on the session the check opened.
        let next = try await harness.run(harness.request(token: newToken)).completion()
        #expect(next.outcome() == .complete)
        #expect(server.connectionCount == 2)
    }

    @Test func generationsAreCountedPerHost() async throws {
        let server = try await ReachabilityProbeTests.server(answering: 401)
        let harness = try Harness(port: server.port)
        let west = HostKey("westus.tts.speech.microsoft.com")
        let east = HostKey("eastus.tts.speech.microsoft.com")
        func isAnswered(_ host: HostKey, _ generation: UInt64) async -> Bool {
            let result = await harness.client.probe(ProbeRequest(session: SessionKey(host: host, generation: generation)))
            if case .answered = result.check { return true }
            #expect(result == .failed(urlErrorCode: URLError.Code.cancelled.rawValue))
            return false
        }

        #expect(await isAnswered(west, 3))
        #expect(await isAnswered(west, 3))
        // Older than the newest one seen for this host, whether it was ever used or not.
        #expect(await !isAnswered(west, 2))
        // Another host has generations of its own.
        #expect(await isAnswered(east, 1))
        #expect(await isAnswered(west, 4))
        #expect(await !isAnswered(west, 3))
        #expect(await isAnswered(east, 1))
        #expect(server.requests.count == 5)
    }

    @Test func everySessionIsConfiguredToSendAndKeepNothingOfItsOwn() {
        let configuration = SpeechSessionConfiguration.make()
        #expect(configuration.urlCache == nil)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
        #expect(configuration.httpCookieStorage == nil)
        #expect(!configuration.httpShouldSetCookies)
        #expect(configuration.httpCookieAcceptPolicy == .never)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(!configuration.waitsForConnectivity)
        #expect(configuration.timeoutIntervalForResource >= 24 * 3_600)
    }

    @Test func aTextRequestCarriesItsAllowanceAndItsIdleTimeout() throws {
        let harness = try Harness(port: 9)
        let restricted = harness.request(
            idleSeconds: 7, network: NetworkAllowance(allowsCellular: false, allowsExpensive: false, allowsConstrained: false))
        guard case .ready(let request) = RequestFactory.text(restricted, secrets: Fake.secrets(), endpoint: nil) else {
            Issue.record("no request")
            return
        }
        #expect(request.url?.absoluteString == "https://westus.tts.speech.microsoft.com/cognitiveservices/v1")
        #expect(request.httpMethod == "POST")
        #expect(!request.allowsCellularAccess)
        #expect(!request.allowsExpensiveNetworkAccess)
        #expect(!request.allowsConstrainedNetworkAccess)
        #expect(request.timeoutInterval == 7)
        #expect(request.cachePolicy == .reloadIgnoringLocalCacheData)
        #expect(!request.httpShouldHandleCookies)

        guard case .ready(let open) = RequestFactory.text(harness.request(), secrets: Fake.secrets(), endpoint: nil) else {
            Issue.record("no request")
            return
        }
        #expect(open.allowsCellularAccess)
        #expect(open.allowsExpensiveNetworkAccess)
        #expect(open.allowsConstrainedNetworkAccess)
        #expect(open.timeoutInterval == RetryDefaults.idleTimeoutSeconds)
    }

    @Test func aCheckRequestGoesToTheHostsVoiceListWithoutAKey() throws {
        let request = try #require(RequestFactory.check(host: Fake.host, timeoutSeconds: 11, endpoint: nil))
        #expect(request.url?.absoluteString == "https://westus.tts.speech.microsoft.com/cognitiveservices/voices/list")
        #expect(request.httpMethod == "GET")
        #expect(request.httpBody == nil)
        #expect(request.allHTTPHeaderFields == ["User-Agent": "NovelHere", "Accept-Language": "en"])
        #expect(request.allowsCellularAccess)
        #expect(request.allowsExpensiveNetworkAccess)
        #expect(request.allowsConstrainedNetworkAccess)
        #expect(request.cachePolicy == .reloadIgnoringLocalCacheData)
        #expect(!request.httpShouldHandleCookies)
        #expect(request.timeoutInterval == 11)
        #expect(RequestFactory.check(host: HostKey("example.com"), timeoutSeconds: 11, endpoint: nil) == nil)
    }

    @Test func theTestEndpointReplacesSchemeHostAndPortOnly() throws {
        let request = try #require(RequestFactory.check(
            host: Fake.host, timeoutSeconds: 11, endpoint: EndpointOverride(scheme: "http", host: "127.0.0.1", port: 8_123)))
        #expect(request.url?.absoluteString == "http://127.0.0.1:8123/cognitiveservices/voices/list")
    }
}
