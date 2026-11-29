import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSConfig
import TTSControl
@testable import AzureTTS

/// PLAN 6.7 rule 5: "URLSession never retries the POST by itself." An answer of 401 with a
/// challenge URLSession knows (an authenticating gateway or proxy in the service's place)
/// made it send the whole request, key and text, a second time while reporting one 401.
/// Found in review; every such challenge is now refused.
@Suite(.timeLimit(.minutes(1)))
struct ChallengeTests {
    /// Answers every request on every connection with a 401 that carries `challenge`.
    static func server(challenging challenge: String, extraHeaders: [String] = []) async throws -> LoopbackServer {
        try await LoopbackServer.start { connection, _ in
            while await connection.readRequest() != nil {
                await connection.send(responseHead(401, ["WWW-Authenticate: \(challenge)", "Content-Length: 0"] + extraHeaders))
            }
        }
    }

    @Test(arguments: [
        #"Basic realm="gateway""#,
        #"Digest realm="gateway", nonce="0123456789abcdef", qop="auth""#,
        "NTLM",
        "Negotiate",
    ])
    func aChallengedPostIsSentOnce(challenge: String) async throws {
        let server = try await Self.server(challenging: challenge, extraHeaders: ["Retry-After: 45"])
        let harness = try Harness(port: server.port)
        let transcript = try await harness.run(harness.request())
        let completion = try transcript.completion()

        #expect(server.requests.count == 1, "the POST reached the server \(server.requests.count) times")
        #expect(server.connectionCount == 1)
        #expect(harness.transactions.count == 1)
        #expect(harness.transactions.allSatisfy { $0.count == 1 && !TransportEvidence.wasResent($0) })

        // The answer that carried the challenge is the response, and the request simply
        // ended with it: not an error, and not a cancel of ours.
        #expect(transcript.heads == [ResponseHead(status: 401, retryAfterSeconds: 45)])
        #expect(completion.report == AttemptReport(requestStarted: true, bodyFullySent: true, httpStatus: 401))
        #expect(completion.hints == ServerHints(retryAfter: 45))
        #expect(completion.outcome() == .httpStatus(401))
        #expect(AttemptClassifier.cost(of: completion.outcome()).characters == .none)
    }

    /// The keyless check was doubled the same way. An answer that asks for credentials is
    /// an answer: the host was reached.
    @Test func aChallengedCheckIsSentOnceAndIsAnAnswer() async throws {
        let server = try await Self.server(challenging: #"Basic realm="gateway""#)
        let harness = try Harness(port: server.port)
        let result = await harness.client.probe(harness.checkRequest)

        guard case .answered(status: 401, let roundTrip) = result.check else {
            Issue.record("not answered: \(result)")
            return
        }
        #expect(roundTrip >= 0)
        #expect(result.urlErrorCode == nil)
        #expect(server.requests.map(\.method) == ["GET"])
        #expect(harness.transactions.allSatisfy { $0.count == 1 })
    }

    /// A scheme URLSession does not answer raises no challenge: the service's own 401.
    @Test func anAnswerWithAnotherSchemeIsAnOrdinaryStatus() async throws {
        let server = try await Self.server(challenging: #"Bearer realm="service""#)
        let harness = try Harness(port: server.port)
        let completion = try await harness.run(harness.request()).completion()

        #expect(server.requests.count == 1)
        #expect(completion.report == AttemptReport(requestStarted: true, bodyFullySent: true, httpStatus: 401))
    }

    /// What a refused challenge ends as, which URLSession reports as "cancelled".
    @Test func aRefusedChallengeIsNeverReadAsACancelOfOurs() async throws {
        let cancelled = URLError(.cancelled)
        #expect(TransportFailure.urlErrorCode(of: cancelled, challengeRefused: true, answered: true) == nil)
        #expect(TransportFailure.urlErrorCode(of: cancelled, challengeRefused: true, answered: false)
            == URLError.Code.userAuthenticationRequired.rawValue)
        // Every other ending keeps its code.
        #expect(TransportFailure.urlErrorCode(of: cancelled, challengeRefused: false, answered: true) == -999)
        #expect(TransportFailure.urlErrorCode(of: URLError(.timedOut), challengeRefused: true, answered: true) == -1001)
        #expect(TransportFailure.urlErrorCode(of: nil, challengeRefused: true, answered: false) == nil)

        let harness = try Harness(port: 9)
        let url = try #require(URL(string: "https://westus.tts.speech.microsoft.com/cognitiveservices/v1"))
        let answer = try #require(HTTPURLResponse(url: url, statusCode: 407, httpVersion: "HTTP/1.1", headerFields: [:]))
        func completion(answer: HTTPURLResponse?, cancelAfterwards: Bool) async throws -> SynthesisCompletion {
            let queue = SynthesisEventQueue()
            let transfer = SynthesisTransfer(
                request: harness.request(), receiver: queue, startedAt: 0, clock: SystemTimeSource(), onEnd: {})
            transfer.challengeRefused(answer: answer)
            if cancelAfterwards { transfer.cancel() }
            transfer.completed(error: cancelled)
            return try await Transcript(draining: queue).completion()
        }

        // A sign-in demanded before any answer: nothing was sent, and the link is not
        // trusted, which a cancel of ours would have left as it was.
        let unanswered = try await completion(answer: nil, cancelAfterwards: false)
        #expect(unanswered.report.urlErrorCode == URLError.Code.userAuthenticationRequired.rawValue)
        #expect(!unanswered.report.cancelledByUs)
        #expect(unanswered.outcome() == .neverSent(.connection))

        // A cancel that crosses the refusal changes nothing.
        let crossed = try await completion(answer: answer, cancelAfterwards: true)
        #expect(crossed.report.urlErrorCode == nil)
        #expect(!crossed.report.cancelledByUs)
        #expect(crossed.outcome() == .httpStatus(407))
    }
}
